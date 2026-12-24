using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Kerass.Api;
using Kerass.Core;
using Microsoft.AspNetCore.Builder;
using Xunit;

namespace Kerass.IntegrationTests;

// Contenidos hostiles, con la API en memoria. Todos llevan una marca que no debe volver a aparecer.
public sealed class HostileReportTests
{
    private const string Secret = "SECRETO-FICTICIO-7391";

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    private static string ReportOk => Encoding.UTF8.GetString(Samples.Bytes("examples", "report-ok")).TrimEnd();

    private static readonly Dictionary<string, (Func<byte[]> Body, int Status, string Code)> Cases = new()
    {
        ["cinco mil niveles"] = (() => Utf8(new string('[', 5_000) + $"\"{Secret}\"" + new string(']', 5_000)), 400, "json_invalid"),
        ["cien mil listas sin cerrar"] = (() => Utf8($"[\"{Secret}\"," + new string('[', 100_000)), 400, "json_invalid"),
        ["miles de campos desconocidos"] = (() => Edit(report =>
        {
            for (var i = 0; i < 5_000; i++) { report[$"{Secret}-{i}"] = i; }
        }), 422, "report_invalid"),
        ["una lista enorme de números"] = (() => Edit(report => report[Secret] = new JsonArray([.. Enumerable.Repeat(0, 100_000).Select(n => JsonValue.Create(n))])), 422, "report_invalid"),
        ["un texto enorme"] = (() => Edit(report => report["report_id"] = Secret + new string('a', 200_000)), 422, "report_invalid"),
        ["un nombre de campo enorme"] = (() => Edit(report => report[Secret + new string('a', 200_000)] = 1), 422, "report_invalid"),
        ["un número de cien mil cifras"] = (() => Utf8(ReportOk[..^1] + $",\"{Secret}\":" + new string('9', 100_000) + "}"), 422, "report_invalid"),
        ["un exponente imposible"] = (() => Utf8(ReportOk[..^1] + $",\"{Secret}\":1e999999999}}"), 422, "report_invalid"),
        ["demasiadas comprobaciones"] = (() => Edit(report => Repeat(report, "checks", 201)), 422, "too_many_items"),
        ["demasiados hallazgos"] = (() => Edit(report => report["findings"] = new JsonArray([.. Enumerable.Range(0, 201).Select(_ => JsonValue.Create(Secret))])), 422, "too_many_items"),
        ["saltos de línea para falsear registros"] = (() => Edit(report => report["schema_version"] = $"1.0\r\nInforme: resultado valid {Secret}"), 422, "version_not_supported"),
        ["un campo repetido"] = (() => Utf8($"{{\"{Secret}\":1,\"{Secret}\":2}}"), 400, "json_invalid"),
        ["contenido después del informe"] = (() => Utf8(ReportOk + Secret), 400, "json_invalid"),
        ["un byte nulo"] = (() => Utf8(ReportOk + "\0" + Secret), 400, "json_invalid"),
        ["comentarios"] = (() => Utf8($"/* {Secret} */" + ReportOk), 400, "json_invalid"),
        ["medio carácter"] = (() => Utf8($"{{\"{Secret}\":\"\\ud800\"}}"), 400, "json_invalid"),
        ["marca BOM"] = (() => [0xEF, 0xBB, 0xBF, .. Utf8(ReportOk)], 400, "json_invalid"),
        ["UTF-16"] = (() => Encoding.Unicode.GetBytes(ReportOk + Secret), 400, "json_invalid"),
        ["un cuerpo que no es un objeto"] = (() => Utf8($"\"{Secret}\""), 422, "report_invalid"),
        ["un cuerpo nulo"] = (() => Utf8("null"), 422, "report_invalid"),
    };

    public static TheoryData<string> CaseNames => [.. Cases.Keys];

    [Theory]
    [MemberData(nameof(CaseNames))]
    public async Task Un_contenido_hostil_recibe_su_error_y_el_servicio_sigue_bien(string name)
    {
        using var api = new TestApi();
        var (body, status, code) = Cases[name];

        var answer = await api.SendAsync(TestApi.Json(body()));

        Assert.Equal((status, code), ((int)answer.Status, answer.Code));
        AssertHarmless(answer);
        Assert.Equal(HttpStatusCode.OK, (await api.SendAsync(ReportOk)).Status);
        AssertCleanLogs(api, 2);
    }

    [Fact]
    public async Task El_maximo_de_comprobaciones_se_admite()
    {
        using var api = new TestApi();

        Assert.Equal(HttpStatusCode.OK, (await api.SendAsync(TestApi.Json(Edit(report => Repeat(report, "checks", ReportLimits.MaxChecks))))).Status);
    }

    [Fact]
    public async Task Un_informe_cortado_en_cualquier_punto_responde_400()
    {
        using var api = new TestApi();
        var report = Utf8(ReportOk);

        for (var length = 0; length < report.Length; length++)
        {
            var answer = await api.SendAsync(TestApi.Json(report[..length]));
            Assert.True(answer.Status == HttpStatusCode.BadRequest && answer.Code == "json_invalid", $"Cortado en {length}: {answer.Status}");
        }
        AssertCleanLogs(api, report.Length);
    }

    // La semilla fija hace que los informes dañados sean siempre los mismos.
    [Fact]
    public async Task Dos_mil_informes_danados_reciben_la_respuesta_que_decide_Kerass_Core()
    {
        using var api = new TestApi();
        var random = new Random(20261224);
        var validator = new ReportValidator();
        var seen = new HashSet<int>();

        for (var i = 0; i < 2_000; i++)
        {
            var report = Utf8(ReportOk);
            for (var changes = random.Next(1, 4); changes > 0; changes--) { report[random.Next(report.Length)] = (byte)random.Next(256); }
            var errors = validator.Validate(report).Errors;

            var answer = await api.SendAsync(TestApi.Json(report));

            var expected = errors.Count == 0 ? 200 : HttpError.For(errors[0].Kind).Status;
            Assert.True(expected == (int)answer.Status, $"Informe {i}: {(int)answer.Status} en vez de {expected}");
            seen.Add(expected);
        }
        Assert.Superset(new HashSet<int> { 400, 422 }, seen);
        AssertCleanLogs(api, 2_000);
    }

    [Fact]
    public async Task Mil_repeticiones_reciben_la_misma_respuesta()
    {
        using var api = new TestApi();

        for (var i = 0; i < 1_000; i++) { Assert.Equal("""{"status":"valid","stored":false}""", (await api.SendAsync(ReportOk)).Body); }
    }

    // Todavía no se detectan duplicados (D-39): esta prueba cambiará cuando se guarden los informes.
    [Fact]
    public async Task El_mismo_identificador_con_otro_contenido_tambien_es_valido()
    {
        using var api = new TestApi();
        var other = Edit(report => report["collected_at"] = "2026-01-02T03:04:05Z");

        Assert.Equal(HttpStatusCode.OK, (await api.SendAsync(ReportOk)).Status);
        Assert.Equal(HttpStatusCode.OK, (await api.SendAsync(TestApi.Json(other))).Status);
    }

    // Con ventanas fijas, el segundo grupo entraría entero al empezar la ventana siguiente.
    [Fact]
    public async Task El_cupo_no_admite_una_rafaga_doble_al_cambiar_de_ventana()
    {
        using var api = new TestApi(TestApi.ManyRequests with { RequestsPerWindow = 5, Window = TimeSpan.FromSeconds(6) });

        Assert.Equal(1, await AcceptedAsync(1));
        await Task.Delay(TimeSpan.FromSeconds(4.5), Stop);
        Assert.Equal(4, await AcceptedAsync(5));
        await Task.Delay(TimeSpan.FromSeconds(2.5), Stop);
        // Ya ha pasado una ventana desde la primera petición, pero no desde las otras cuatro.
        Assert.InRange(await AcceptedAsync(5), 0, 1);

        // Y el cupo se recupera. .NET avanza los tramos con un temporizador, así que puede tardar algo más de una ventana.
        var recovered = 0;
        for (var i = 0; i < 40 && recovered == 0; i++)
        {
            await Task.Delay(500, Stop);
            recovered = await AcceptedAsync(1);
        }
        Assert.Equal(1, recovered);

        async Task<int> AcceptedAsync(int count)
        {
            var accepted = 0;
            for (var i = 0; i < count; i++) { if ((await api.SendAsync(ReportOk)).Status == HttpStatusCode.OK) { accepted++; } }
            return accepted;
        }
    }

    [Fact]
    public async Task Solo_se_validan_cuatro_a_la_vez_y_el_resto_recibe_503()
    {
        using var open = new ManualResetEventSlim();
        var (running, highest) = (0, 0);
        using var api = new TestApi(TestApi.ManyRequests with { ValidationWait = TimeSpan.FromMilliseconds(300) }, _ =>
        {
            var now = Interlocked.Increment(ref running);
            lock (open) { highest = Math.Max(highest, now); }
            open.Wait(TimeSpan.FromSeconds(30));
            Interlocked.Decrement(ref running);
            return new([]);
        });
        // Task.Run: en memoria, la petición se ejecuta en el hilo de quien la envía.
        var inside = Enumerable.Range(0, 4).Select(_ => Task.Run(() => api.SendAsync("{}"), Stop)).ToArray();
        await WaitUntilAsync(() => Volatile.Read(ref running) == 4);

        var rejected = await Task.WhenAll(Enumerable.Range(0, 6).Select(_ => api.SendAsync("{}")));
        open.Set();
        var accepted = await Task.WhenAll(inside);

        Assert.All(rejected, answer => Assert.Equal((503, "service_busy", 60), ((int)answer.Status, answer.Code, (int)answer.RetryAfter!.Value.TotalSeconds)));
        Assert.All(accepted, answer => Assert.Equal(HttpStatusCode.OK, answer.Status));
        Assert.Equal(4, highest);
        Assert.Equal(HttpStatusCode.OK, (await api.SendAsync("{}")).Status);
    }

    [Fact]
    public async Task Un_fallo_al_validar_no_ocupa_el_hueco_para_siempre()
    {
        using var api = new TestApi(validate: _ => throw new InvalidOperationException(Secret));

        for (var i = 0; i < 10; i++) { Assert.Equal("internal_error", (await api.SendAsync("{}")).Code); }
    }

    [Fact]
    public async Task Si_el_cliente_se_va_mientras_espera_turno_no_se_valida()
    {
        using var open = new ManualResetEventSlim();
        var validated = 0;
        using var api = new TestApi(TestApi.ManyRequests with { ParallelValidations = 1, ValidationWait = TimeSpan.FromSeconds(30) }, _ =>
        {
            Interlocked.Increment(ref validated);
            open.Wait(TimeSpan.FromSeconds(30));
            return new([]);
        });
        var first = Task.Run(() => api.SendAsync("{}"), Stop);
        await WaitUntilAsync(() => Volatile.Read(ref validated) == 1);

        using var client = api.CreateClient();
        using var leave = new CancellationTokenSource(TimeSpan.FromMilliseconds(300));
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => client.PostAsync(ReportReception.Route, TestApi.Json("{}"u8.ToArray()), leave.Token));
        Assert.Contains("resultado client_closed, 2 bytes", Assert.Single(await api.Logs.WaitForReportAsync()));
        open.Set();
        await first;

        Assert.Equal(1, validated);
    }

    [Fact]
    public async Task Un_fallo_al_leer_responde_500_sin_el_mensaje()
    {
        using var api = new TestApi(before: app => app.Use((context, next) =>
        {
            context.Request.Body = new BrokenStream();
            return next(context);
        }));

        var answer = await api.SendAsync("{}");

        Assert.Equal((500, "internal_error"), ((int)answer.Status, answer.Code));
        AssertHarmless(answer);
        Assert.Matches(@"\|Error\|.*causa NotSupportedException en Kerass\.\S+\|$", Assert.Single(api.Logs.Reports));
        Assert.DoesNotContain(api.Logs.All, line => line.Contains(Secret));
    }

    [Fact]
    public async Task Un_fallo_al_responder_corta_la_conexion_y_no_registra_el_mensaje()
    {
        using var api = new TestApi(before: app => app.Use((context, next) =>
        {
            context.Response.Body = new BrokenStream();
            return next(context);
        }));

        await Assert.ThrowsAnyAsync<Exception>(() => api.SendAsync(ReportOk));

        Assert.Contains(api.Logs.Reports, line => line.Contains("|Error|") && line.Contains("causa NotSupportedException"));
        Assert.DoesNotContain(api.Logs.All, line => line.Contains(Secret));
    }

    private static async Task WaitUntilAsync(Func<bool> condition)
    {
        for (var i = 0; i < 400 && !condition(); i++) { await Task.Delay(25, Stop); }
        Assert.True(condition());
    }

    private static void AssertHarmless(Answer answer)
    {
        Assert.Equal("application/problem+json", answer.ContentType);
        Assert.DoesNotContain(Secret, answer.Body);
        Assert.InRange(answer.Body.Length, 1, 4_096);
    }

    // Una línea por petición, con la forma prevista y nada más.
    private static void AssertCleanLogs(TestApi api, int requests)
    {
        Assert.DoesNotContain(api.Logs.All, line => line.Contains(Secret));
        Assert.Equal(requests, api.Logs.Reports.Length);
        Assert.All(api.Logs.Reports, line =>
            Assert.Matches(@"^Kerass\.Api\.Reports\|Information\|Informe: resultado [a-z_]+, \d+ bytes, \d+ ms\|\z", line));
    }

    private static byte[] Utf8(string text) => Encoding.UTF8.GetBytes(text);

    private static byte[] Edit(Action<JsonNode> change)
    {
        var report = JsonNode.Parse(ReportOk)!;
        change(report);
        return Utf8(report.ToJsonString());
    }

    private static void Repeat(JsonNode report, string list, int count)
    {
        var item = report[list]![0]!;
        report[list] = new JsonArray([.. Enumerable.Range(0, count).Select(_ => item.DeepClone())]);
    }

    // Falla al leer y al escribir, con la marca en el mensaje.
    private sealed class BrokenStream : MemoryStream
    {
        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) => throw new NotSupportedException(Secret);
        public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancellationToken = default) => throw new NotSupportedException(Secret);
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException(Secret);
        public override void Write(ReadOnlySpan<byte> buffer) => throw new NotSupportedException(Secret);
    }
}
