using System.Globalization;
using System.Text.Json;
using Kerass.Admin;
using Kerass.Storage;
using Npgsql;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;
using static Kerass.IntegrationTests.TestIncidents;

namespace Kerass.IntegrationTests;

// Consulta del último estado y de los informes recibidos (D-51), con la herramienta y PostgreSQL real.
public sealed class ReportQueryTests
{
    private const string Nowhere = "00000000-0000-4000-8000-000000000000";

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Un_equipo_sin_informes_lo_dice()
    {
        var agent = await NewAgentAsync();

        Assert.Equal(["sin informes", "-", "-", "0", "Puesto ficticio"], await StatusAsync(agent));
        Assert.Equal("Ese equipo no ha enviado informes.\n", await OkAsync(["report", "list", .. Target(agent)]));
    }

    [Fact]
    public async Task El_ultimo_estado_sigue_a_los_informes()
    {
        var agent = await NewAgentAsync();
        var reports = new[] { Report(agent, -60), Report(agent, -50, free: 7), Report(agent, -40, free: 2) };
        string[] states = ["correcto", "aviso", "crítico"];

        for (var index = 0; index < reports.Length; index++)
        {
            await SavedAsync(agent, reports[index]);
            var status = await StatusAsync(agent);
            Assert.Equal((states[index], CollectedAt(reports[index]), index == 0 ? "0" : "1"), (status[0], status[1], status[3]));
        }

        // Del más reciente al más antiguo, y solo el último es el actual.
        var list = await ReportsAsync(agent);
        Assert.Equal(reports.Reverse().Select(IdOf), list.Select(row => row[0]));
        Assert.Equal(reports.Reverse().Select(CollectedAt), list.Select(row => row[2]));
        Assert.Equal(["crítico sí sí", "aviso sí -", "correcto sí -"], list.Select(row => $"{row[1]} {row[4]} {row[5]}"));
        Assert.Equal((await StatusAsync(agent))[2], list[0][3]);
        Assert.Equal(IdOf(reports[2]), Assert.Single(await ReportsAsync(agent, "--limit", "1"))[0]);
    }

    [Fact]
    public async Task Una_incidencia_resuelta_deja_de_contar()
    {
        var agent = await NewAgentAsync();
        await SavedAsync(agent, Report(agent, -30, free: 2));
        await SavedAsync(agent, Report(agent, -20));
        Assert.Equal("correcto 1", $"{(await StatusAsync(agent))[0]} {(await StatusAsync(agent))[3]}");
        await SavedAsync(agent, Report(agent, -10));
        Assert.Equal("correcto 0", $"{(await StatusAsync(agent))[0]} {(await StatusAsync(agent))[3]}");
    }

    [Fact]
    public async Task Un_informe_atrasado_aparece_en_la_lista_y_no_cambia_el_ultimo_estado()
    {
        var agent = await NewAgentAsync();
        var (current, late) = (Report(agent, -10, free: 2), Report(agent, -300));
        await SavedAsync(agent, current);
        var before = await StatusAsync(agent);

        await SavedAsync(agent, late);

        Assert.Equal("crítico", before[0]);
        Assert.Equal(before, await StatusAsync(agent));
        Assert.Equal([$"{IdOf(late)} correcto sí -", $"{IdOf(current)} crítico sí sí"], (await ReportsAsync(agent)).Select(row => $"{row[0]} {row[1]} {row[4]} {row[5]}"));
    }

    // Adelantado años, o atrasado más de 25 horas: cuenta la hora de recepción y se avisa.
    [Theory]
    [InlineData(5_000_000)]
    [InlineData(-3_000)]
    public async Task Un_reloj_equivocado_se_senala_y_no_bloquea_los_siguientes(int minutes)
    {
        var agent = await NewAgentAsync();
        var wrong = Report(agent, minutes, free: 2);
        await SavedAsync(agent, wrong);

        var status = await StatusAsync(agent);
        Assert.Equal("crítico", status[0]);
        Assert.NotEqual(CollectedAt(wrong), status[1]);
        Assert.InRange(Parse(status[1]) - Parse(status[2]), TimeSpan.Zero, TimeSpan.FromSeconds(30));
        var row = Assert.Single(await ReportsAsync(agent));
        Assert.Equal((CollectedAt(wrong), "no", "sí"), (row[2], row[4], row[5]));

        await SavedAsync(agent, Report(agent, 1));
        Assert.Equal("correcto", (await StatusAsync(agent))[0]);
        Assert.Equal(["sí sí", "no -"], (await ReportsAsync(agent)).Select(item => $"{item[4]} {item[5]}"));
    }

    [Fact]
    public async Task Un_reenvio_y_un_conflicto_no_anaden_filas_ni_cambian_el_estado()
    {
        var agent = await NewAgentAsync();
        var report = Report(agent, -10, free: 2);
        await SavedAsync(agent, report);
        var before = (Status: await StatusTextAsync(agent), Reports: await OkAsync(["report", "list", .. Target(agent)]));

        Assert.Equal(SaveResult.AlreadySaved, await SaveAsync(agent, report));
        Assert.Equal(SaveResult.Conflict, await SaveAsync(agent, [.. report, (byte)' ']));

        Assert.Equal(before, (await StatusTextAsync(agent), await OkAsync(["report", "list", .. Target(agent)])));
    }

    [Fact]
    public async Task Cada_organizacion_ve_solo_lo_suyo()
    {
        var (mine, stranger) = (await NewAgentAsync(), await NewAgentAsync());
        var neighbour = await NewAgentAsync(mine.Device.OrganizationId);
        await SavedAsync(stranger, Report(stranger, -10, free: 2));
        await SavedAsync(neighbour, Report(neighbour, -10, free: 2));

        // El vecino comparte organización: sale en la lista, sin mezclar su estado ni sus incidencias.
        var status = await StatusTextAsync(mine);
        Assert.Equal(3, Lines(status).Length);
        Assert.DoesNotContain($"{stranger.Device.DeviceId}", status);
        Assert.Equal("sin informes 0", $"{(await StatusAsync(mine))[0]} {(await StatusAsync(mine))[3]}");
        Assert.Equal("crítico 1", $"{(await StatusAsync(neighbour))[0]} {(await StatusAsync(neighbour))[3]}");
        Assert.Contains("no ha enviado informes", await OkAsync(["report", "list", .. Target(mine)]));

        foreach (var device in new[] { stranger.Device.DeviceId, Guid.NewGuid() })
        {
            Assert.Equal((AdminCli.Rejected, "", "No existe ese equipo en esa organización.\n"),
                await RunCliAsync(AsAdmin, "report", "list", "--organization", $"{mine.Device.OrganizationId}", "--device", $"{device}"));
        }
        foreach (var args in new string[][] { ["device", "status"], ["report", "list", "--device", $"{stranger.Device.DeviceId}"] })
        {
            Assert.Equal((AdminCli.Rejected, "", "No existe esa organización.\n"), await RunCliAsync(AsAdmin, [.. args, "--organization", $"{Guid.NewGuid()}"]));
        }
    }

    [Fact]
    public async Task No_muestran_la_instalacion_ni_la_huella_ni_el_contenido()
    {
        var agent = await NewAgentAsync();
        await SavedAsync(agent, Report(agent, -10, free: 2));
        var hash = await ReadAsync<string>(AsAdmin, agent.Device, "SELECT encode(content_hash, 'hex') FROM reports");

        var text = await StatusTextAsync(agent) + await OkAsync(["report", "list", .. Target(agent)]);

        foreach (var hidden in new[] { $"{agent.Installation}", hash, "disk.", "C:", "{" }) { Assert.DoesNotContain(hidden, text, StringComparison.OrdinalIgnoreCase); }
    }

    // xmin cambia aunque se escriba el mismo valor. Con el equipo bloqueado por otro, una consulta que bloquease filas no terminaría.
    [Fact]
    public async Task Solo_leen_y_no_esperan_a_quien_escribe()
    {
        var agent = await NewAgentAsync();
        await SavedAsync(agent, Report(agent, -10, free: 2));
        const string Snapshot =
            """
            SELECT concat_ws('/', (SELECT string_agg(concat(xmin, xmax, t), ';' ORDER BY id) FROM devices t), (SELECT string_agg(concat(xmin, xmax, t), ';') FROM reports t),
                (SELECT string_agg(concat(xmin, xmax, t), ';') FROM device_status t), (SELECT string_agg(concat(xmin, xmax, t), ';') FROM incidents t),
                (SELECT string_agg(concat(xmin, xmax, t), ';') FROM tickets t), (SELECT string_agg(concat(xmin, xmax, t), ';' ORDER BY id) FROM audit_log t))
            """;
        var before = await ReadAsync<string>(AsAdmin, agent.Device, Snapshot);

        await StatusTextAsync(agent);
        await ReportsAsync(agent);
        Assert.Equal(before, await ReadAsync<string>(AsAdmin, agent.Device, Snapshot));

        await using var impatient = NpgsqlDataSource.Create(Connect("kerass_admin", "prueba-administracion") + ";Options=-c lock_timeout=200ms");
        await using var holder = await AsAdmin.OpenConnectionAsync(Stop);
        await using var transaction = await holder.BeginTransactionAsync(Stop);
        await using var hold = new NpgsqlCommand($"SELECT set_config('kerass.organization_id', '{agent.Device.OrganizationId}', true); SELECT 1 FROM devices FOR UPDATE", holder);
        await hold.ExecuteNonQueryAsync(Stop);
        Assert.Equal(AdminCli.Done, (await RunCliAsync(impatient, "device", "status", "--organization", $"{agent.Device.OrganizationId}")).Code);
        Assert.Equal(AdminCli.Done, (await RunCliAsync(impatient, ["report", "list", .. Target(agent)])).Code);
    }

    [Theory]
    [InlineData("device", "status")]
    [InlineData("device", "status", "--organization", "marca-ficticia")]
    [InlineData("device", "status", "--organization", Nowhere, "--limit", "5")]
    [InlineData("report", "marca-ficticia")]
    [InlineData("report", "list", "--organization", Nowhere)]
    [InlineData("report", "list", "--device", Nowhere)]
    [InlineData("report", "list", "--organization", Nowhere, "--device", "marca-ficticia")]
    [InlineData("report", "list", "--organization", Nowhere, "--device", Nowhere, "--limit", "0")]
    [InlineData("report", "list", "--organization", Nowhere, "--device", Nowhere, "--limit", "501")]
    [InlineData("report", "list", "--organization", Nowhere, "--device", Nowhere, "--limit", "marca-ficticia")]
    public async Task Una_orden_mal_escrita_se_rechaza_sin_repetir_lo_escrito(params string[] args)
    {
        var (code, output, error) = await RunCliAsync(AsAdmin, args);

        Assert.Equal((AdminCli.BadUsage, ""), (code, output));
        Assert.DoesNotContain("marca-ficticia", error);
    }

    [Fact]
    public async Task Sin_base_de_datos_o_con_otra_cuenta_lo_dicen_sin_detalles()
    {
        await using var stopped = NpgsqlDataSource.Create("Host=127.0.0.1;Port=1;Database=kerass;Username=kerass_admin;Password=marca-ficticia;Timeout=2");
        foreach (var args in new string[][] { ["device", "status", "--organization", Nowhere], ["report", "list", "--organization", Nowhere, "--device", Nowhere] })
        {
            foreach (var account in new[] { stopped, AsApi })
            {
                var (code, output, error) = await RunCliAsync(account, args);
                Assert.Equal((AdminCli.Unavailable, ""), (code, output));
                foreach (var hidden in new[] { "marca-ficticia", "kerass_", "127.0.0.1" }) { Assert.DoesNotContain(hidden, error); }
            }
        }
    }

    // --- Ayudas ---

    private static string[] Target(Agent agent) => ["--organization", $"{agent.Device.OrganizationId}", "--device", $"{agent.Device.DeviceId}"];

    private static Task<string> StatusTextAsync(Agent agent) => OkAsync("device", "status", "--organization", $"{agent.Device.OrganizationId}");

    // Las celdas del equipo, sin su identificador.
    private static async Task<string[]> StatusAsync(Agent agent) => Cells(Assert.Single(Lines(await StatusTextAsync(agent)), line => line.StartsWith($"{agent.Device.DeviceId}", StringComparison.Ordinal)))[1..];

    private static async Task<string[][]> ReportsAsync(Agent agent, params string[] more) =>
        [.. Lines(await OkAsync(["report", "list", .. Target(agent), .. more])).Skip(1).Select(Cells)];

    private static string[] Lines(string text) => text.Split('\n', StringSplitOptions.RemoveEmptyEntries);

    private static string[] Cells(string line) => line.Split("  ", StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

    private static string IdOf(byte[] report) => Text(report, "report_id");

    private static string CollectedAt(byte[] report) => Text(report, "collected_at").Replace('T', ' ').TrimEnd('Z');

    private static string Text(byte[] report, string name)
    {
        using var document = JsonDocument.Parse(report);
        return document.RootElement.GetProperty(name).GetString()!;
    }

    private static DateTime Parse(string date) => DateTime.ParseExact(date, "yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);

    private static async Task<string> OkAsync(params string[] args)
    {
        var (code, output, error) = await RunCliAsync(AsAdmin, args);
        Assert.Equal((AdminCli.Done, ""), (code, error));
        return output;
    }

    private static async Task<(int Code, string Output, string Error)> RunCliAsync(NpgsqlDataSource account, params string[] args)
    {
        using var output = new StringWriter { NewLine = "\n" };
        using var error = new StringWriter { NewLine = "\n" };
        // Redirigida: a diferencia del código de alta, esto sí se puede guardar en un archivo.
        var code = await new AdminCli(account, output, error, outputIsRedirected: true).RunAsync(args, Stop);
        return (code, output.ToString(), error.ToString());
    }
}
