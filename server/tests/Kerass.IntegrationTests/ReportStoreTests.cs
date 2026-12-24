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
        var device = await NewDeviceAsync();
        var json = Samples.Bytes("examples", name);
        var report = JsonNode.Parse(json)!;

        Assert.Equal(SaveResult.Saved, await SaveAsync(device, json));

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
        var device = await NewDeviceAsync();
        var json = Report();
        // Los mismos datos con un espacio más: son otros bytes.
        byte[] other = [.. json, (byte)' '];

        Assert.Equal(SaveResult.Saved, await SaveAsync(device, json));
        Assert.Equal(SaveResult.AlreadySaved, await SaveAsync(device, json));
        Assert.Equal(SaveResult.Conflict, await SaveAsync(device, other));

        Assert.Equal(1L, await CountAsync(device));
        Assert.Equal(SHA256.HashData(json), await ReadAsync<byte[]>(AsApi, device, "SELECT content_hash FROM reports"));
    }

    [Fact]
    public async Task Dos_equipos_pueden_usar_el_mismo_identificador_de_informe()
    {
        var first = await NewDeviceAsync();
        var second = await NewDeviceAsync(first.OrganizationId);

        Assert.Equal(SaveResult.Saved, await SaveAsync(first, Report()));
        Assert.Equal(SaveResult.Saved, await SaveAsync(second, Report()));
    }

    [Theory]
    [InlineData(false, SaveResult.AlreadySaved)]
    [InlineData(true, SaveResult.Conflict)]
    public async Task Veinte_envios_simultaneos_dejan_un_solo_informe(bool different, SaveResult others)
    {
        await using var wide = NpgsqlDataSource.Create(Connect("kerass_api", "prueba-api", pool: 10));
        var store = new ReportStore(wide);
        var device = await NewDeviceAsync();
        var bodies = Enumerable.Range(0, 20).Select(i => different ? [.. Report(), .. Encoding.ASCII.GetBytes(new string(' ', i))] : Report()).ToArray();

        var results = await Task.WhenAll(bodies.Select(json => Task.Run(() => store.SaveAsync(device, json, Validator.Validate(json), Stop), Stop)));

        Assert.Single(results, SaveResult.Saved);
        Assert.Equal(19, results.Count(result => result == others));
        Assert.Equal(1L, await CountAsync(device));
    }

    // Otra transacción ocupa la clave: el guardado queda esperando y se cancela a mitad.
    [Fact]
    public async Task Un_guardado_interrumpido_no_deja_nada_y_se_puede_repetir()
    {
        await using var single = NpgsqlDataSource.Create(Connect("kerass_api", "prueba-api", pool: 1));
        var device = await NewDeviceAsync();
        await using (var connection = await AsApi.OpenConnectionAsync(Stop))
        await using (var transaction = await connection.BeginTransactionAsync(Stop))
        {
            await using var hold = new NpgsqlCommand(
                $"""
                SELECT set_config('kerass.organization_id', '{device.OrganizationId}', true), set_config('kerass.device_id', '{device.DeviceId}', true);
                INSERT INTO reports (organization_id, device_id, report_id, content_hash, schema_version, collected_at, overall_status)
                VALUES ('{device.OrganizationId}', '{device.DeviceId}', '{JsonNode.Parse(Report())!["report_id"]}', sha256('x'), '1.0', now(), 'ok')
                """, connection);
            await hold.ExecuteNonQueryAsync(Stop);

            using var cancel = new CancellationTokenSource(TimeSpan.FromSeconds(1));
            await Assert.ThrowsAnyAsync<OperationCanceledException>(
                () => new ReportStore(single).SaveAsync(device, Report(), Validator.Validate(Report()), cancel.Token));
        } // Sin confirmar: también se deshace.

        Assert.Equal(0L, await CountAsync(device));
        Assert.Equal(SaveResult.Saved, await new ReportStore(single).SaveAsync(device, Report(), Validator.Validate(Report()), Stop));
    }

    [Fact]
    public async Task Un_equipo_que_no_existe_no_guarda_nada()
    {
        var device = new DeviceIdentity((await NewDeviceAsync()).OrganizationId, Guid.NewGuid());

        var error = await Assert.ThrowsAsync<PostgresException>(() => SaveAsync(device, Report()));

        Assert.Equal(PostgresErrorCodes.ForeignKeyViolation, error.SqlState);
        Assert.Equal(0L, await CountAsync(device));
    }

    [Fact]
    public async Task Un_informe_no_valido_no_llega_a_la_base()
    {
        var device = await NewDeviceAsync();
        var json = Samples.Bytes("invalid", "unknown-root-field");

        await Assert.ThrowsAsync<ArgumentException>(() => SaveAsync(device, json));

        Assert.Equal(0L, await CountAsync(device));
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

    private static byte[] Report() => Samples.Bytes("examples", "report-ok");

    private static Task<SaveResult> SaveAsync(DeviceIdentity device, byte[] json) => Store.SaveAsync(device, json, Validator.Validate(json), Stop);

    private static Task<long> CountAsync(DeviceIdentity device) => ReadAsync<long>(AsApi, device, "SELECT count(*) FROM reports");
}
