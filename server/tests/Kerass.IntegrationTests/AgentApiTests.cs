using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json.Nodes;
using Kerass.Api;
using Kerass.Core;
using Kerass.Storage;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;

namespace Kerass.IntegrationTests;

// Alta y envío de informes ficticios, con la API y PostgreSQL reales (bloque 4C).
public sealed class AgentApiTests
{
    private static readonly DeviceAdministration Administration = new(AsAdmin);

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    // --- Alta ---

    [Fact]
    public async Task Un_equipo_se_da_de_alta_y_guarda_informes()
    {
        using var api = NewApi();
        var device = await NewDeviceAsync();

        var agent = await EnrollByApiAsync(api, device);

        AssertAnswer(await SendAsync(api, agent), 202, "accepted");
        AssertAnswer(await SendAsync(api, agent), 202, "duplicate");
        AssertAnswer(await SendAsync(api, agent, [.. agent.Report(), (byte)' ']), 409, "report_conflict");
        Assert.True(JsonNode.DeepEquals(JsonNode.Parse(agent.Report()), JsonNode.Parse(await ReadAsync<string>(AsAdmin, device, "SELECT max(body::text) FROM reports"))));
        Assert.Equal(1L, await CountAsync(device));
        Assert.Equal("code.issued,device.enrolled", await ReadAsync<string>(AsAdmin, device, "SELECT string_agg(action, ',' ORDER BY id) FROM audit_log"));
        AssertCleanLogs(api, agent);
    }

    [Fact]
    public async Task La_credencial_no_se_puede_guardar_en_cache()
    {
        using var api = NewApi();
        using var client = api.NewClient();
        client.DefaultRequestHeaders.Authorization = new("Bearer", await IssueAsync(await NewDeviceAsync()));

        using var response = await client.PostAsync(Enrollment.Route, TestApi.Json(Installation(Guid.NewGuid())), Stop);

        Assert.Equal(HttpStatusCode.Created, response.StatusCode);
        Assert.True(response.Headers.CacheControl!.NoStore);
    }

    [Fact]
    public async Task Un_codigo_sirve_una_sola_vez_tambien_con_veinte_usos_a_la_vez()
    {
        using var api = NewApi();
        var device = await NewDeviceAsync();
        var code = await IssueAsync(device);

        var answers = await Task.WhenAll(Enumerable.Range(0, 20).Select(_ => Task.Run(() => EnrollAsync(api, code, Installation(Guid.NewGuid())), Stop)));

        Assert.Single(answers, answer => answer.Status == HttpStatusCode.Created);
        Assert.All(answers.Where(answer => answer.Status != HttpStatusCode.Created), answer => AssertAnswer(answer, 401, "unauthorized"));
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, device, "SELECT count(*) FROM agent_credentials"));
    }

    // La misma respuesta en todos los casos: no se dice por qué no sirve.
    [Fact]
    public async Task Un_codigo_que_no_sirve_responde_siempre_igual()
    {
        using var api = NewApi();
        var agent = await NewAgentAsync();
        var cancelled = await IssueAsync(agent.Device);
        await IssueAsync(agent.Device);
        string?[] secrets = ["Bearer " + cancelled, "Bearer " + Secret.NewEnrollmentCode().Reveal(), "Bearer " + agent.Credential.Reveal(), "Bearer x", "Bearer ", "", "Basic " + cancelled];

        var bodies = new HashSet<string>();
        foreach (var secret in secrets)
        {
            var answer = await api.SendAsync(TestApi.Json(Installation(Guid.NewGuid())), authorization: secret, route: Enrollment.Route);
            AssertAnswer(answer, 401, "unauthorized");
            bodies.Add(answer.Body);
        }

        Assert.Single(bodies);
        AssertAnswer(await SendAsync(api, agent), 202, "accepted");
    }

    [Theory]
    [InlineData("", 400, "json_invalid")]
    [InlineData("{", 400, "json_invalid")]
    [InlineData("null", 422, "enrollment_invalid")]
    [InlineData("{}", 422, "enrollment_invalid")]
    [InlineData("""{"installation_id":1}""", 422, "enrollment_invalid")]
    [InlineData("""{"installation_id":"\ud800"}""", 422, "enrollment_invalid")]
    [InlineData("""{"installation_id":"no-es-un-uuid"}""", 422, "enrollment_invalid")]
    [InlineData("""{"installation_id":"22222222-2222-4222-8222-22222222222A"}""", 422, "enrollment_invalid")]
    [InlineData("""{"installation_id":"22222222-2222-4222-8222-222222222222\n"}""", 422, "enrollment_invalid")]
    [InlineData("""{"installation_id":"22222222-2222-4222-8222-222222222222","equipo":"x"}""", 422, "enrollment_invalid")]
    [InlineData("""{"installation_id":"22222222-2222-4222-8222-222222222222","installation_id":"22222222-2222-4222-8222-222222222222"}""", 400, "json_invalid")]
    public async Task Una_peticion_de_alta_incorrecta_no_gasta_el_codigo(string body, int status, string code)
    {
        using var api = NewApi();
        var secret = await IssueAsync(await NewDeviceAsync());

        AssertAnswer(await EnrollAsync(api, secret, Encoding.UTF8.GetBytes(body)), status, code);
        AssertAnswer(await EnrollAsync(api, secret, [.. Installation(Guid.NewGuid()), .. new byte[Enrollment.MaxBytes].Select(_ => (byte)' ')]), 413, "enrollment_too_large");

        Assert.Equal(HttpStatusCode.Created, (await EnrollAsync(api, secret, Installation(Guid.NewGuid()))).Status);
    }

    [Fact]
    public async Task Una_instalacion_de_otra_ficha_responde_409_y_no_gasta_el_codigo()
    {
        using var api = NewApi();
        var first = await NewAgentAsync();
        var code = await IssueAsync(await NewDeviceAsync(first.Device.OrganizationId));

        AssertAnswer(await EnrollAsync(api, code, Installation(first.Installation)), 409, "installation_in_use");

        Assert.Equal(HttpStatusCode.Created, (await EnrollAsync(api, code, Installation(Guid.NewGuid()))).Status);
        AssertAnswer(await SendAsync(api, first), 202, "accepted");
    }

    // --- Autenticación y revocación ---

    [Fact]
    public async Task Sin_una_credencial_activa_responde_401_y_no_se_lee_el_informe()
    {
        using var api = NewApi();
        var agent = await NewAgentAsync();
        var credential = agent.Credential.Reveal();
        string[] secrets = ["", "Bearer", "Bearer " + TestApi.Credential, "Basic " + credential, "Bearer " + credential + "x", "Bearer " + credential[..^1],
            credential, "Bearer " + await IssueAsync(agent.Device), "Bearer kerass_agent_" + new string('ñ', 43)];

        foreach (var secret in secrets) { AssertAnswer(await api.SendAsync(TestApi.Json(agent.Report()), authorization: secret), 401, "unauthorized"); }

        Assert.Equal(0L, await CountAsync(agent.Device));
        Assert.All(api.Logs.Reports, line => Assert.Contains("unauthorized, 0 bytes", line));
    }

    [Fact]
    public async Task Revocar_tiene_efecto_en_la_siguiente_peticion_y_una_nueva_alta_devuelve_el_acceso()
    {
        using var api = NewApi();
        var agent = await NewAgentAsync();
        AssertAnswer(await SendAsync(api, agent), 202, "accepted");

        await RevokeAsync(agent);
        // Tampoco se confirma un informe que ya estaba guardado.
        AssertAnswer(await SendAsync(api, agent), 401, "unauthorized");

        var renewed = await EnrollByApiAsync(api, agent.Device);
        AssertAnswer(await SendAsync(api, agent), 401, "unauthorized");
        var next = JsonNode.Parse(renewed.Report())!;
        next["report_id"] = Guid.NewGuid().ToString();
        AssertAnswer(await SendAsync(api, renewed, Encoding.UTF8.GetBytes(next.ToJsonString())), 202, "accepted");
        // La ficha conserva su historial.
        Assert.Equal(2L, await CountAsync(agent.Device));
    }

    // La credencial es válida al empezar y se revoca mientras se valida el informe.
    [Fact]
    public async Task Revocar_con_el_informe_en_camino_impide_guardarlo()
    {
        var agent = await NewAgentAsync();
        var validator = new ReportValidator();
        using var api = NewApi(validate: json =>
        {
            RevokeAsync(agent).GetAwaiter().GetResult();
            return validator.Validate(json);
        });

        AssertAnswer(await Task.Run(() => SendAsync(api, agent), Stop), 401, "unauthorized");

        Assert.Equal(0L, await CountAsync(agent.Device));
    }

    [Fact]
    public async Task Un_equipo_no_puede_enviar_en_nombre_de_otro()
    {
        using var api = NewApi();
        var agent = await NewAgentAsync();
        var colleague = await NewAgentAsync(agent.Device.OrganizationId);
        var stranger = await NewAgentAsync();

        foreach (var other in new[] { colleague, stranger })
        {
            AssertAnswer(await SendAsync(api, agent, other.Report()), 403, "installation_mismatch");
            Assert.Equal(0L, await CountAsync(other.Device));
        }
        Assert.Equal(0L, await CountAsync(agent.Device));
    }

    [Fact]
    public async Task Un_informe_que_no_cumple_el_contrato_no_se_guarda()
    {
        using var api = NewApi();
        var agent = await NewAgentAsync();

        AssertAnswer(await SendAsync(api, agent, Samples.Bytes("invalid", "unknown-root-field")), 422, "report_invalid");

        Assert.Equal(0L, await CountAsync(agent.Device));
    }

    [Fact]
    public async Task Veinte_envios_simultaneos_dejan_un_informe()
    {
        using var api = NewApi();
        var agent = await NewAgentAsync();

        var answers = await Task.WhenAll(Enumerable.Range(0, 20).Select(_ => Task.Run(() => SendAsync(api, agent), Stop)));

        Assert.All(answers, answer => Assert.Equal(HttpStatusCode.Accepted, answer.Status));
        Assert.Single(answers, answer => answer.Body.Contains("accepted"));
        Assert.Equal(1L, await CountAsync(agent.Device));
    }

    // --- Límites, con los valores reales ---

    [Fact]
    public async Task Cada_equipo_tiene_su_propio_cupo_de_60_por_minuto()
    {
        using var api = NewApi(new AgentLimits());
        var (busy, other) = (await NewAgentAsync(), await NewAgentAsync());

        for (var i = 0; i < 60; i++) { Assert.Equal(HttpStatusCode.Accepted, (await SendAsync(api, busy)).Status); }

        var rejected = await SendAsync(api, busy);
        AssertAnswer(rejected, 429, "too_many_requests");
        Assert.Equal(TimeSpan.FromSeconds(60), rejected.RetryAfter);
        AssertAnswer(await SendAsync(api, other), 202, "accepted");
    }

    [Fact]
    public async Task Un_equipo_no_puede_tener_mas_de_cuatro_envios_a_la_vez()
    {
        using var open = new ManualResetEventSlim();
        var running = 0;
        var validator = new ReportValidator();
        using var api = NewApi(new AgentLimits { ParallelValidations = 10 }, json =>
        {
            Interlocked.Increment(ref running);
            open.Wait(TimeSpan.FromSeconds(30));
            return validator.Validate(json);
        });
        var (busy, other) = (await NewAgentAsync(), await NewAgentAsync());
        var inside = Enumerable.Range(0, 4).Select(_ => Task.Run(() => SendAsync(api, busy), Stop)).ToArray();
        await WaitUntilAsync(() => Volatile.Read(ref running) == 4);

        AssertAnswer(await SendAsync(api, busy), 429, "too_many_requests");
        var second = Task.Run(() => SendAsync(api, other), Stop);
        await WaitUntilAsync(() => Volatile.Read(ref running) == 5);
        open.Set();

        Assert.All(await Task.WhenAll(inside), answer => Assert.Equal(HttpStatusCode.Accepted, answer.Status));
        AssertAnswer(await second, 202, "accepted");
        // Los huecos se sueltan al terminar.
        AssertAnswer(await SendAsync(api, busy), 202, "duplicate");
    }

    [Fact]
    public async Task La_peticion_de_alta_11_en_un_minuto_responde_429_y_no_afecta_a_los_informes()
    {
        using var api = NewApi(new AgentLimits());
        var agent = await NewAgentAsync();

        for (var i = 0; i < 10; i++) { AssertAnswer(await EnrollAsync(api, "x", Installation(Guid.NewGuid())), 401, "unauthorized"); }

        AssertAnswer(await EnrollAsync(api, "x", Installation(Guid.NewGuid())), 429, "too_many_requests");
        AssertAnswer(await SendAsync(api, agent), 202, "accepted");
    }

    // --- Fallos de la base de datos ---

    [Fact]
    public async Task Sin_base_de_datos_responde_503_y_no_registra_nada_de_la_conexion()
    {
        const string password = "CLAVE-FICTICIA-7391";
        using var silent = new TcpListener(IPAddress.Loopback, 0);
        silent.Start();
        var port = ((IPEndPoint)silent.LocalEndpoint).Port;
        // Nadie escucha en el primer puerto; en el segundo aceptan la conexión y no contestan.
        foreach (var address in new[] { "Port=1", $"Port={port}" })
        {
            using var api = NewApi(database: $"{Connect("kerass_api", password, host: "127.0.0.1")};{address};Timeout=2");
            var clock = Stopwatch.StartNew();

            var report = await api.SendAsync(TestApi.Json(Samples.Bytes("examples", "report-ok")));
            var enrollment = await EnrollAsync(api, Secret.NewEnrollmentCode().Reveal(), Installation(Guid.NewGuid()));

            foreach (var answer in new[] { report, enrollment })
            {
                AssertAnswer(answer, 503, "database_unavailable");
                Assert.NotNull(answer.RetryAfter);
            }
            Assert.InRange(clock.Elapsed.TotalSeconds, 0, 15);
            Assert.DoesNotContain(api.Logs.All, line => line.Contains(password) || line.Contains("kerass_api"));
        }
    }

    [Fact]
    public async Task Si_la_base_corta_la_conexion_responde_503_y_despues_se_recupera_sola()
    {
        using var api = NewApi(database: ApiConnection + ";Application Name=corte");
        var agent = await NewAgentAsync();
        AssertAnswer(await SendAsync(api, agent), 202, "accepted");

        // La propia cuenta puede cerrar sus conexiones: equivale a reiniciar PostgreSQL.
        await RunAsync(AsApi, null, "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE application_name = 'corte'");
        var answers = new List<Answer>();
        for (var i = 0; i < 5; i++) { answers.Add(await SendAsync(api, agent)); }

        AssertAnswer(answers[^1], 202, "duplicate");
        Assert.All(answers, answer => Assert.Contains((int)answer.Status, new[] { 202, 503 }));
        Assert.Equal(1L, await CountAsync(agent.Device));
    }

    [Fact]
    public async Task Un_defecto_al_guardar_responde_500_sin_detalles()
    {
        const string secret = "SECRETO-FICTICIO-7391";
        using var api = new TestApi(save: (_, _, _, _) => throw new InvalidOperationException(secret));

        var answer = await api.SendAsync(TestApi.Json(Samples.Bytes("examples", "report-ok")));

        AssertAnswer(answer, 500, "internal_error");
        Assert.DoesNotContain(api.Logs.All, line => line.Contains(secret));
    }

    // --- Rutas ---

    [Fact]
    public async Task La_ruta_provisional_sin_autenticacion_ya_no_existe()
    {
        using var api = NewApi();

        Assert.Equal(HttpStatusCode.NotFound, (await api.SendAsync(TestApi.Json([]), route: "/api/v1/agent/reports/validate")).Status);
    }

    // --- Ayudas ---

    private static TestApi NewApi(AgentLimits? limits = null, ValidateReport? validate = null, string? database = null) =>
        new(limits, validate, database: database ?? ApiConnection);

    private static async Task<string> IssueAsync(DeviceIdentity device) =>
        (await Administration.IssueCodeAsync(device.OrganizationId, device.DeviceId, Stop)).Code.Reveal();

    private static Task<bool> RevokeAsync(Agent agent) => Administration.RevokeAsync(agent.Device.OrganizationId, agent.Device.DeviceId, Stop);

    private static byte[] Installation(Guid id) => Encoding.UTF8.GetBytes($$"""{"installation_id":"{{id}}"}""");

    private static Task<Answer> EnrollAsync(TestApi api, string code, byte[] body) =>
        api.SendAsync(TestApi.Json(body), authorization: "Bearer " + code, route: Enrollment.Route);

    private static async Task<EnrolledByApi> EnrollByApiAsync(TestApi api, DeviceIdentity device)
    {
        var (code, installation) = (await IssueAsync(device), Guid.NewGuid());
        var answer = await EnrollAsync(api, code, Installation(installation));
        Assert.Equal(HttpStatusCode.Created, answer.Status);
        Assert.Equal(["credential"], answer.Json.EnumerateObject().Select(property => property.Name));
        return new(code, answer.Json.GetProperty("credential").GetString()!, installation);
    }

    private sealed record EnrolledByApi(string Code, string Credential, Guid Installation)
    {
        public byte[] Report() => Encoding.UTF8.GetBytes(Encoding.UTF8.GetString(Samples.Bytes("examples", "report-ok"))
            .Replace("11111111-1111-4111-8111-111111111111", Installation.ToString(), StringComparison.Ordinal));
    }

    private static Task<Answer> SendAsync(TestApi api, Agent agent, byte[]? report = null) =>
        api.SendAsync(TestApi.Json(report ?? agent.Report()), authorization: "Bearer " + agent.Credential.Reveal());

    private static Task<Answer> SendAsync(TestApi api, EnrolledByApi agent, byte[]? report = null) =>
        api.SendAsync(TestApi.Json(report ?? agent.Report()), authorization: "Bearer " + agent.Credential);

    private static void AssertAnswer(Answer answer, int status, string code)
    {
        Assert.Equal((status, code), ((int)answer.Status, answer.Json.GetProperty(status == 202 ? "status" : "code").GetString()));
    }

    // Una línea por petición, y ningún secreto ni identificador en ninguna de ellas.
    private static void AssertCleanLogs(TestApi api, EnrolledByApi agent)
    {
        var id = JsonNode.Parse(agent.Report())!["report_id"]!.GetValue<string>();
        Assert.DoesNotContain(api.Logs.All, line => new[] { agent.Code, agent.Credential, agent.Installation.ToString(), id }.Any(line.Contains));
        Assert.Matches(@"^Kerass\.Api\.Enrollment\|Information\|Alta: resultado enrolled, \d+ bytes, \d+ ms\|$",
            Assert.Single(api.Logs.All, line => line.StartsWith("Kerass.Api.Enrollment", StringComparison.Ordinal)));
        Assert.Equal(3, api.Logs.Reports.Length);
    }

    private static Task<long> CountAsync(DeviceIdentity device) => ReadAsync<long>(AsAdmin, device, "SELECT count(*) FROM reports");

    private static async Task WaitUntilAsync(Func<bool> condition)
    {
        for (var i = 0; i < 400 && !condition(); i++) { await Task.Delay(25, Stop); }
        Assert.True(condition());
    }
}
