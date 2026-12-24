using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Kerass.Api;
using Kerass.Core;
using Xunit;

namespace Kerass.IntegrationTests;

// La ruta provisional de informes, con la API en memoria.
public sealed class ReportReceptionTests
{
    // Marca ficticia: no debe aparecer en ninguna respuesta ni en ningún registro.
    private const string Secret = "SECRETO-FICTICIO-7391";

    public static TheoryData<string> Valid => Samples.Names("examples");
    public static TheoryData<string> Invalid => Samples.Names("invalid");

    [Theory]
    [MemberData(nameof(Valid))]
    public async Task Un_informe_valido_responde_200_sin_guardarlo(string name)
    {
        using var api = new TestApi();

        // Repetirlo da lo mismo: no se recuerda nada entre peticiones.
        for (var i = 0; i < 2; i++)
        {
            var answer = await api.SendAsync(TestApi.Json(Samples.Bytes("examples", name)));

            Assert.Equal(HttpStatusCode.OK, answer.Status);
            Assert.Equal("""{"status":"valid","stored":false}""", answer.Body);
        }
    }

    [Theory]
    [MemberData(nameof(Invalid))]
    public async Task Un_informe_invalido_responde_422_con_su_error(string name)
    {
        using var api = new TestApi();
        var bytes = Samples.Bytes("invalid", name);
        var expected = Assert.Single(new ReportValidator().Validate(bytes).Errors);

        var answer = await api.SendAsync(TestApi.Json(bytes));

        AssertProblem(answer, 422, name.StartsWith("unsupported-", StringComparison.Ordinal) ? "version_not_supported" : "report_invalid");
        var error = Assert.Single(answer.Json.GetProperty("errors").EnumerateArray());
        Assert.Equal(expected.Code, error.GetProperty("code").GetString());
        Assert.Equal(expected.Path, error.GetProperty("path").GetString());
    }

    [Fact]
    public void Hay_3_ejemplos_validos_y_20_invalidos()
    {
        Assert.Equal(3, Valid.Count);
        Assert.Equal(20, Invalid.Count);
    }

    // Si se añade una categoría a ErrorKind y no se traduce, esta prueba falla.
    [Fact]
    public void Cada_categoria_tiene_su_codigo_HTTP()
    {
        var expected = new Dictionary<ErrorKind, int>
        {
            [ErrorKind.TooLarge] = 413,
            [ErrorKind.Json] = 400,
            [ErrorKind.Version] = 422,
            [ErrorKind.Limit] = 422,
            [ErrorKind.Contract] = 422,
            [ErrorKind.Semantic] = 422,
            [ErrorKind.Timeout] = 503,
        };

        Assert.Equal(expected, Enum.GetValues<ErrorKind>().ToDictionary(kind => kind, kind => HttpError.For(kind).Status));
        Assert.Throws<ArgumentOutOfRangeException>(() => HttpError.For((ErrorKind)999));
    }

    [Theory]
    [InlineData("")]
    [InlineData("{")]
    [InlineData("""{"schema_version":"1.0","schema_version":"1.0"}""")]
    public async Task Un_JSON_incorrecto_responde_400(string json)
    {
        using var api = new TestApi();

        AssertProblem(await api.SendAsync(json), 400, "json_invalid");
    }

    [Fact]
    public async Task Los_bytes_que_no_son_UTF8_responden_400()
    {
        using var api = new TestApi();

        AssertProblem(await api.SendAsync(TestApi.Json([(byte)'"', 0xFF, (byte)'"'])), 400, "json_invalid");
    }

    [Fact]
    public async Task Demasiados_elementos_responden_422()
    {
        using var api = new TestApi();
        var report = Report();
        var check = report["checks"]![0]!;
        report["checks"] = new JsonArray([.. Enumerable.Range(0, ReportLimits.MaxChecks + 1).Select(_ => check.DeepClone())]);

        AssertProblem(await api.SendAsync(report.ToJsonString()), 422, "too_many_items");
    }

    [Fact]
    public async Task Una_fecha_que_no_existe_responde_422()
    {
        using var api = new TestApi();
        var report = Report();
        report["collected_at"] = "2026-02-30T10:00:00Z";

        var answer = await api.SendAsync(report.ToJsonString());

        AssertProblem(answer, 422, "report_invalid");
        Assert.Equal("date_not_real", answer.Json.GetProperty("errors")[0].GetProperty("code").GetString());
    }

    [Theory]
    [InlineData("text/plain")]
    [InlineData("application/problem+json")]
    [InlineData("application/json; charset=utf-16")]
    public async Task Otro_tipo_de_contenido_responde_415(string contentType)
    {
        using var api = new TestApi();

        AssertProblem(await api.SendAsync(TestApi.Json(Samples.Bytes("examples", "report-ok"), contentType)), 415, "unsupported_media_type");
    }

    [Fact]
    public async Task Sin_tipo_de_contenido_responde_415()
    {
        using var api = new TestApi();

        AssertProblem(await api.SendAsync(new ByteArrayContent(Samples.Bytes("examples", "report-ok"))), 415, "unsupported_media_type");
    }

    [Theory]
    [InlineData("gzip")]
    [InlineData("br")]
    [InlineData("identity")]
    public async Task Un_cuerpo_con_compresion_declarada_responde_415(string encoding)
    {
        using var api = new TestApi();
        var content = TestApi.Json(Samples.Bytes("examples", "report-ok"));
        content.Headers.ContentEncoding.Add(encoding);

        AssertProblem(await api.SendAsync(content), 415, "unsupported_media_type");
    }

    [Theory]
    [InlineData("application/json; charset=utf-8")]
    [InlineData("Application/JSON; charset=\"UTF-8\"")]
    public async Task UTF8_declarado_se_admite(string contentType)
    {
        using var api = new TestApi();

        Assert.Equal(HttpStatusCode.OK, (await api.SendAsync(TestApi.Json(Samples.Bytes("examples", "report-ok"), contentType))).Status);
    }

    // En memoria no interviene Kestrel: comprueba la segunda barrera, la de nuestra lectura.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task La_lectura_limita_el_tamano_aunque_no_se_declare(bool declared)
    {
        using var api = new TestApi();

        Assert.Equal(HttpStatusCode.OK, (await api.SendAsync(Content(ReportLimits.MaxBytes))).Status);
        AssertProblem(await api.SendAsync(Content(ReportLimits.MaxBytes + 1)), 413, "report_too_large");
        AssertProblem(await api.SendAsync(Content(ReportLimits.MaxBytes * 4)), 413, "report_too_large");

        if (!declared)
        {
            // Nunca se guarda más de un byte por encima del límite.
            Assert.All(api.Logs.Reports[1..], line => Assert.Contains($" {ReportLimits.MaxBytes + 1} bytes", line));
        }

        HttpContent Content(int size)
        {
            var content = TestApi.Json(Samples.Padded(size));
            return declared ? content : new UndeclaredLength(content);
        }
    }

    [Fact]
    public async Task El_plazo_de_validacion_agotado_responde_503_con_espera()
    {
        using var api = new TestApi(validate: _ => new([new(ErrorKind.Timeout, "pattern_timeout", "/checks/0/target")]));

        var answer = await api.SendAsync("{}");

        AssertProblem(answer, 503, "validation_timeout");
        Assert.Equal(TimeSpan.FromSeconds(60), answer.RetryAfter);
    }

    [Fact]
    public async Task Un_fallo_inesperado_responde_500_sin_detalles()
    {
        using var api = new TestApi(validate: _ => throw new InvalidOperationException(Secret));

        var answer = await api.SendAsync("{}");

        AssertProblem(answer, 500, "internal_error");
        Assert.DoesNotContain(Secret, answer.Body);
        Assert.DoesNotContain(api.Logs.All, line => line.Contains(Secret));
        // Queda el tipo y el método, que son nombres del código; el mensaje, no.
        Assert.Matches(@"\|Error\|Informe: resultado internal_error, 2 bytes, \d+ ms, causa InvalidOperationException en Kerass\.\S+\|$", Assert.Single(api.Logs.Reports));
    }

    // Con el límite real, sin sustituir.
    [Fact]
    public async Task La_peticion_61_en_un_minuto_responde_429_con_espera()
    {
        using var api = new TestApi(new ReceptionLimits());

        for (var i = 0; i < 60; i++) { Assert.Equal(HttpStatusCode.UnsupportedMediaType, (await api.SendAsync(new ByteArrayContent([]))).Status); }
        var answer = await api.SendAsync("{}");

        AssertProblem(answer, 429, "too_many_requests");
        Assert.Equal(TimeSpan.FromSeconds(60), answer.RetryAfter);
        // El límite es de la ruta de informes: la de salud sigue respondiendo.
        using var client = api.CreateClient();
        Assert.Equal("Healthy", await client.GetStringAsync("/health/live", TestContext.Current.CancellationToken));
    }

    [Fact]
    public void El_plazo_de_recepcion_es_de_30_segundos() => Assert.Equal(TimeSpan.FromSeconds(30), new ReceptionLimits().BodyTimeout);

    [Fact]
    public async Task La_ruta_solo_admite_POST()
    {
        using var api = new TestApi();
        using var client = api.CreateClient();

        using var response = await client.GetAsync(ReportReception.Route, TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.MethodNotAllowed, response.StatusCode);
    }

    // La marca viaja en un valor, en el nombre de un campo, en la dirección, en una cabecera y en un JSON roto.
    [Fact]
    public async Task Nada_de_lo_recibido_aparece_en_respuestas_ni_registros()
    {
        using var api = new TestApi();
        var value = Report();
        value["report_id"] = Secret;
        var name = Report();
        name[Secret] = Secret;
        string[] bodies = [value.ToJsonString(), name.ToJsonString(), "{\"" + Secret + "\":", Report().ToJsonString()];

        foreach (var body in bodies)
        {
            var content = TestApi.Json(Encoding.UTF8.GetBytes(body));
            content.Headers.Add("X-Prueba", Secret);
            var answer = await api.SendAsync(content, "?dato=" + Secret);
            Assert.DoesNotContain(Secret, answer.Body);
        }
        AssertProblem(await api.SendAsync(TestApi.Json([], "text/" + Secret)), 415, "unsupported_media_type");

        Assert.DoesNotContain(api.Logs.All, line => line.Contains(Secret));
        // Una línea por petición, solo con resultado, tamaño y duración.
        Assert.Equal(5, api.Logs.Reports.Length);
        Assert.All(api.Logs.Reports, line =>
            Assert.Matches(@"^Kerass\.Api\.Reports\|Information\|Informe: resultado [a-z_]+, \d+ bytes, \d+ ms\|$", line));
        // Tampoco los identificadores de un informe correcto.
        Assert.DoesNotContain(api.Logs.All, line => line.Contains(Report()["report_id"]!.GetValue<string>()));
    }

    private static JsonNode Report() => JsonNode.Parse(Samples.Bytes("examples", "report-ok"))!;

    private static void AssertProblem(Answer answer, int status, string code)
    {
        Assert.Equal(status, (int)answer.Status);
        Assert.Equal("application/problem+json", answer.ContentType);
        Assert.Equal(["title", "status", "code", "errors"], answer.Json.EnumerateObject().Select(property => property.Name));
        Assert.Equal(status, answer.Json.GetProperty("status").GetInt32());
        Assert.Equal(code, answer.Code);
        Assert.Equal(status is 429 or 503, answer.RetryAfter is not null);
    }

    // Oculta el tamaño, como hace un envío por trozos.
    private sealed class UndeclaredLength : HttpContent
    {
        private readonly HttpContent inner;

        public UndeclaredLength(HttpContent inner)
        {
            this.inner = inner;
            Headers.ContentType = inner.Headers.ContentType;
        }

        protected override Task SerializeToStreamAsync(Stream stream, TransportContext? context) => inner.CopyToAsync(stream);

        protected override bool TryComputeLength(out long length)
        {
            length = 0;
            return false;
        }
    }
}
