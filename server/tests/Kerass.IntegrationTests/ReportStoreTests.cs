using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Kerass.Core;
using Kerass.Storage;
using Npgsql;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;

namespace Kerass.IntegrationTests;

// Guardado de informes ficticios en un PostgreSQL real.
public sealed class ReportStoreTests
{
    private static readonly ReportStore Store = new(AsApi);
    private static readonly ReportValidator Validator = new();

    public static TheoryData<string> Valid => Samples.Names("examples");

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    [Theory]
    [MemberData(nameof(Valid))]
    public async Task Un_informe_valido_se_guarda_entero(string name)
    {
        var agent = await NewAgentAsync();
        var (device, json) = (agent.Device, agent.Report(name));
        var report = JsonNode.Parse(json)!;

        Assert.Equal(SaveResult.Saved, await SaveAsync(agent, json));

        Assert.True(JsonNode.DeepEquals(report, JsonNode.Parse(await ReadAsync<string>(AsApi, device, "SELECT body::text FROM reports"))));
        Assert.Equal(SHA256.HashData(json), await ReadAsync<byte[]>(AsApi, device, "SELECT content_hash FROM reports"));
        Assert.Equal($"{report["report_id"]}|1.0|{report["overall_status"]}|{report["collected_at"]}|t", await ReadAsync<string>(AsApi, device,
            """
            SELECT concat_ws('|', report_id, schema_version, overall_status,
                to_char(collected_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'), now() - received_at < interval '1 minute') FROM reports
            """));
    }

    [Fact]
    public async Task Un_reenvio_no_duplica_y_otro_contenido_es_un_conflicto()
    {
        var agent = await NewAgentAsync();
        var (device, json) = (agent.Device, agent.Report());
        // Los mismos datos con un espacio más: son otros bytes.
        byte[] other = [.. json, (byte)' '];

        Assert.Equal(SaveResult.Saved, await SaveAsync(agent, json));
        Assert.Equal(SaveResult.AlreadySaved, await SaveAsync(agent, json));
        Assert.Equal(SaveResult.Conflict, await SaveAsync(agent, other));

        Assert.Equal(1L, await CountAsync(device));
        Assert.Equal(SHA256.HashData(json), await ReadAsync<byte[]>(AsApi, device, "SELECT content_hash FROM reports"));
    }

    [Fact]
    public async Task Dos_equipos_pueden_usar_el_mismo_identificador_de_informe()
    {
        var first = await NewAgentAsync();
        var second = await NewAgentAsync(first.Device.OrganizationId);

        Assert.Equal(SaveResult.Saved, await SaveAsync(first, first.Report()));
        Assert.Equal(SaveResult.Saved, await SaveAsync(second, second.Report()));
    }

    [Theory]
    [InlineData(false, SaveResult.AlreadySaved)]
    [InlineData(true, SaveResult.Conflict)]
    public async Task Veinte_envios_simultaneos_dejan_un_solo_informe(bool different, SaveResult others)
    {
        await using var wide = NpgsqlDataSource.Create(Connect("kerass_api", "prueba-api", pool: 10));
        var store = new ReportStore(wide);
        var agent = await NewAgentAsync();
        var device = agent.Device;
        var bodies = Enumerable.Range(0, 20).Select(i => different ? [.. agent.Report(), .. Encoding.ASCII.GetBytes(new string(' ', i))] : agent.Report()).ToArray();

        var results = await Task.WhenAll(bodies.Select(json => Task.Run(() => store.SaveAsync(agent.Credential.Hash(), json, Validator.Validate(json), Stop), Stop)));

        Assert.Single(results, SaveResult.Saved);
        Assert.Equal(19, results.Count(result => result == others));
        Assert.Equal(1L, await CountAsync(device));
    }

    // Otra transacción ocupa la clave: el guardado queda esperando y se cancela a mitad.
    [Fact]
    public async Task Un_guardado_interrumpido_no_deja_nada_y_se_puede_repetir()
    {
        await using var single = NpgsqlDataSource.Create(Connect("kerass_api", "prueba-api", pool: 1));
        var agent = await NewAgentAsync();
        var (device, report) = (agent.Device, agent.Report());
        await using (var connection = await AsApi.OpenConnectionAsync(Stop))
        await using (var transaction = await connection.BeginTransactionAsync(Stop))
        {
            await using var hold = new NpgsqlCommand(
                $"""
                SELECT set_config('kerass.organization_id', '{device.OrganizationId}', true), set_config('kerass.device_id', '{device.DeviceId}', true);
                INSERT INTO reports (organization_id, device_id, report_id, content_hash, schema_version, collected_at, overall_status)
                VALUES ('{device.OrganizationId}', '{device.DeviceId}', '{JsonNode.Parse(report)!["report_id"]}', sha256('x'), '1.0', now(), 'ok')
                """, connection);
            await hold.ExecuteNonQueryAsync(Stop);

            using var cancel = new CancellationTokenSource(TimeSpan.FromSeconds(1));
            await Assert.ThrowsAnyAsync<OperationCanceledException>(
                () => new ReportStore(single).SaveAsync(agent.Credential.Hash(), report, Validator.Validate(report), cancel.Token));
        } // Sin confirmar: también se deshace.

        Assert.Equal(0L, await CountAsync(device));
        Assert.Equal(SaveResult.Saved, await new ReportStore(single).SaveAsync(agent.Credential.Hash(), report, Validator.Validate(report), Stop));
    }

    [Fact]
    public async Task Una_credencial_desconocida_o_revocada_no_guarda_nada()
    {
        var agent = await NewAgentAsync();
        var stranger = agent with { Credential = Secret.NewAgentCredential() };

        Assert.Equal(SaveResult.NotAuthorized, await SaveAsync(stranger, agent.Report()));
        await new DeviceAdministration(AsAdmin).RevokeAsync(agent.Device.OrganizationId, agent.Device.DeviceId, Stop);
        Assert.Equal(SaveResult.NotAuthorized, await SaveAsync(agent, agent.Report()));

        Assert.Equal(0L, await CountAsync(agent.Device));
    }

    [Fact]
    public async Task Un_informe_de_otra_instalacion_no_se_guarda()
    {
        var agent = await NewAgentAsync();
        var colleague = await NewAgentAsync(agent.Device.OrganizationId);

        Assert.Equal(SaveResult.OtherInstallation, await SaveAsync(agent, colleague.Report()));

        Assert.Equal(0L, await CountAsync(agent.Device));
        Assert.Equal(0L, await CountAsync(colleague.Device));
    }

    [Fact]
    public async Task Un_informe_no_valido_no_llega_a_la_base()
    {
        var agent = await NewAgentAsync();
        var json = Samples.Bytes("invalid", "unknown-root-field");

        await Assert.ThrowsAsync<ArgumentException>(() => SaveAsync(agent, json));

        Assert.Equal(0L, await CountAsync(agent.Device));
    }

    // Segunda barrera: la base rechaza datos incorrectos aunque el programa se equivoque.
    [Theory]
    [InlineData("sha256('x')", "'otro'", "'{}'")]
    [InlineData("'\\x00'", "'ok'", "'{}'")]
    [InlineData("sha256('x')", "'ok'", "'[]'")]
    public async Task La_base_rechaza_valores_imposibles(string hash, string status, string body)
    {
        var device = await NewDeviceAsync();

        Assert.Equal(PostgresErrorCodes.CheckViolation, await ErrorOfAsync(AsApi, device,
            "INSERT INTO reports (organization_id, device_id, report_id, content_hash, schema_version, collected_at, overall_status, body) " +
            $"VALUES ($1, $2, gen_random_uuid(), {hash}, '1.0', now(), {status}, {body})", device.OrganizationId, device.DeviceId));
    }

    [Fact]
    public async Task Ready_responde_200_con_la_base_y_503_sin_ella()
    {
        const string password = "CLAVE-FICTICIA-7391";
        string?[] broken =
        [
            Connect("kerass_api", password),
            Connect("kerass_api", password, host: "127.0.0.1"),
            "esto no es una conexión",
            null,
        ];

        using (var api = new TestApi(database: ApiConnection)) { Assert.Equal((HttpStatusCode.OK, "Healthy"), await GetAsync(api, "/health/ready")); }
        foreach (var connection in broken)
        {
            using var api = new TestApi(database: connection);
            Assert.Equal((HttpStatusCode.ServiceUnavailable, "Unhealthy"), await GetAsync(api, "/health/ready"));
            // El programa sigue en marcha: reiniciarlo no arreglaría la base.
            Assert.Equal((HttpStatusCode.OK, "Healthy"), await GetAsync(api, "/health/live"));
            Assert.DoesNotContain(api.Logs.All, line => line.Contains(password) || line.Contains("kerass_api"));
        }
    }

    // Acepta la conexión y no contesta nunca. Sin plazo propio, "ready" esperaría los 10 segundos de la conexión.
    [Fact]
    public async Task Ready_no_espera_a_una_base_que_no_contesta()
    {
        using var silent = new TcpListener(IPAddress.Loopback, 0);
        silent.Start();
        using var api = new TestApi(database: $"{Connect("kerass_api", "x", host: "127.0.0.1")};Port={((IPEndPoint)silent.LocalEndpoint).Port}");
        var clock = Stopwatch.StartNew();

        Assert.Equal((HttpStatusCode.ServiceUnavailable, "Unhealthy"), await GetAsync(api, "/health/ready"));

        Assert.InRange(clock.Elapsed.TotalSeconds, 1.5, 6);
    }

    private static async Task<(HttpStatusCode, string)> GetAsync(TestApi api, string path)
    {
        using var client = api.NewClient();
        using var response = await client.GetAsync(path, Stop);
        return (response.StatusCode, await response.Content.ReadAsStringAsync(Stop));
    }

    private static Task<SaveResult> SaveAsync(Agent agent, byte[] json) => Store.SaveAsync(agent.Credential.Hash(), json, Validator.Validate(json), Stop);

    private static Task<long> CountAsync(DeviceIdentity device) => ReadAsync<long>(AsApi, device, "SELECT count(*) FROM reports");
}
