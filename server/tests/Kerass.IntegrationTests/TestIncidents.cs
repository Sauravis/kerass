using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;
using Kerass.Core;
using Kerass.Itsm;
using Kerass.LeviairSimulator;
using Kerass.Storage;
using Npgsql;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;

namespace Kerass.IntegrationTests;

// Ayudas para las pruebas de incidencias y tickets.
internal static class TestIncidents
{
    private static readonly ReportValidator Validator = new();

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    // Un informe ficticio con todo medido y correcto. "low" es el espacio libre de C:, y "measured" si se pudo medir.
    // Los informes de un mismo equipo se ordenan con "minutes".
    public static byte[] Report(Agent agent, int minutes, int free = 50, bool measured = true, string? severity = null, string target = "C:")
    {
        var report = JsonNode.Parse(agent.Report())!;
        report["report_id"] = Guid.NewGuid().ToString();
        report["collected_at"] = DateTime.UtcNow.AddMinutes(minutes).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);
        severity ??= free < 5 ? "critical" : free < 10 ? "warning" : null;
        report["checks"] = new JsonArray(measured
            ? new JsonObject { ["id"] = "disk.free_space", ["target"] = target, ["status"] = "ok", ["values"] = new JsonObject { ["total_bytes"] = 100, ["free_bytes"] = free, ["free_percent"] = free } }
            : new JsonObject { ["id"] = "disk.free_space", ["target"] = target, ["status"] = "error", ["error_code"] = "FICTICIO" });
        report["findings"] = severity is null || !measured ? new JsonArray()
            : new JsonArray(new JsonObject { ["rule"] = "disk.low_space", ["rule_version"] = 1, ["target"] = target, ["severity"] = severity });
        report["overall_status"] = severity ?? (measured ? "ok" : "warning");
        return Encoding.UTF8.GetBytes(report.ToJsonString());
    }

    public static Task<SaveResult> SaveAsync(Agent agent, byte[] report, bool tickets = true, NpgsqlDataSource? account = null) =>
        new ReportStore(account ?? AsApi, tickets ? agent.Device.OrganizationId : null).SaveAsync(agent.Credential.Hash(), report, Validator.Validate(report), Stop);

    public static async Task SavedAsync(Agent agent, byte[] report, bool tickets = true) => Assert.Equal(SaveResult.Saved, await SaveAsync(agent, report, tickets));

    // "gravedad estado informes_correctos", de la más antigua a la más reciente.
    public static Task<string> IncidentsAsync(Agent agent) => ReadAsync<string>(AsAdmin, agent.Device,
        "SELECT coalesce(string_agg(concat_ws(' ', severity, coalesce(resolved_by, 'open'), healthy_reports), ', ' ORDER BY opened_at, id), '') FROM incidents WHERE device_id = $1", agent.Device.DeviceId);

    public static Task<string> TicketsAsync(Agent agent) => ReadAsync<string>(AsAdmin, agent.Device,
        "SELECT coalesce(string_agg(concat_ws(' ', state, attempts) || CASE WHEN uncertain THEN ' uncertain' ELSE '' END || coalesce(' ' || last_error, ''), ', ' ORDER BY created_at, id), '') FROM tickets WHERE device_id = $1", agent.Device.DeviceId);

    // Toda organización empieza en pausa: hay que reanudarla antes de que lleguen los informes.
    public static Task<bool> ResumeAsync(Agent agent) => new IncidentAdministration(AsAdmin).ResumeAsync(agent.Device.OrganizationId, Stop);

    // Una persona revisa y autoriza todo lo que hay en la cola de ese equipo.
    public static async Task ReleaseAllAsync(Agent agent)
    {
        foreach (var id in await ReadAsync<Guid[]>(AsAdmin, agent.Device, "SELECT array_agg(id) FROM tickets WHERE state = 'pending' AND device_id = $1", agent.Device.DeviceId))
        {
            Assert.True(await new IncidentAdministration(AsAdmin).ReleaseTicketAsync(agent.Device.OrganizationId, id, Stop));
        }
    }

    // Un equipo con una incidencia crítica y su encargo pendiente, con el envío reanudado.
    public static async Task<Agent> WithTicketAsync(Guid? organization = null)
    {
        var agent = await NewAgentAsync(organization);
        await ResumeAsync(agent);
        await SavedAsync(agent, Report(agent, 0, free: 2));
        return agent;
    }
}

// Un reloj que solo avanza cuando se le pide. Los temporizadores siguen siendo reales.
internal sealed class TestClock : TimeProvider
{
    private long offset;

    public override DateTimeOffset GetUtcNow() => base.GetUtcNow() + TimeSpan.FromTicks(Interlocked.Read(ref offset));
    public void Advance(TimeSpan time) => Interlocked.Add(ref offset, time.Ticks);
}

// Un simulador con su propio archivo temporal, y la cuenta para usarlo.
internal sealed class TestItsm : IAsyncDisposable
{
    private readonly DirectoryInfo folder = Directory.CreateTempSubdirectory("kerass");
    private int port;

    public Simulator Simulator { get; private set; } = null!;
    public LeviairAccount Account => new(new($"http://127.0.0.1:{port}"), Simulator.Email, Simulator.Password, Simulator.Category);

    public static async Task<TestItsm> StartAsync()
    {
        var itsm = new TestItsm();
        await itsm.StartSimulatorAsync();
        return itsm;
    }

    // Al volver a arrancar usa el mismo puerto y el mismo archivo.
    public async Task StartSimulatorAsync()
    {
        Simulator = await Simulator.StartAsync(Path.Combine(folder.FullName, "tickets.jsonl"), port);
        port = Simulator.Address.Port;
    }

    public ValueTask StopSimulatorAsync() => Simulator.DisposeAsync();

    public async ValueTask DisposeAsync()
    {
        await Simulator.DisposeAsync();
        folder.Delete(recursive: true);
    }
}
