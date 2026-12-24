using System.Net.Http.Json;
using Kerass.Api;
using Kerass.IntegrationTests;
using Kerass.Itsm;
using Kerass.LeviairSimulator;
using Kerass.Storage;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;

namespace Kerass.LeviairTests;

public enum Target { Simulator, Copy }

// Una petición vista desde fuera de KERASS. El simulador solo apunta la operación.
public sealed record Seen(string Operation, int Status, string[] Fields, string[] Headers);

// Lo mismo contra el simulador y contra la copia: si se comportan distinto, la prueba falla en uno de los dos.
internal abstract class Platform : IAsyncDisposable
{
    public abstract LeviairAccount Account { get; }
    public abstract Task FailAsync(string operation, params Fault[] faults);
    public abstract Task<Seen[]> SeenAsync();
    public abstract ValueTask DisposeAsync();

    public async Task<string[]> OperationsAsync() => [.. (await SeenAsync()).Select(seen => seen.Operation)];

    public static async Task<Platform> StartAsync(Target target) => target == Target.Copy ? await CopyPlatform.StartAsync() : new SimulatedPlatform(await TestItsm.StartAsync());

    private sealed class SimulatedPlatform(TestItsm itsm) : Platform
    {
        public override LeviairAccount Account => itsm.Account;
        public override Task FailAsync(string operation, params Fault[] faults) { itsm.Simulator.Fail(operation, faults); return Task.CompletedTask; }
        public override Task<Seen[]> SeenAsync() => Task.FromResult<Seen[]>([.. itsm.Simulator.Requests.Select(operation => new Seen(operation, -1, [], []))]);
        public override ValueTask DisposeAsync() => itsm.DisposeAsync();
    }
}

// La copia, siempre a través del intermediario. La dirección está escrita aquí: estas pruebas no pueden apuntar a otro LEVIAIR.
internal sealed class CopyPlatform : Platform
{
    public const string Email = "kerass@leviair-copia.example";
    public static readonly Uri Address = new("https://leviair-copia:8443");

    private static readonly HttpClient Control = new() { BaseAddress = new("http://leviair-copia:9100"), DefaultRequestHeaders = { { "X-Control-Token", Read("PROXY_CONTROL_TOKEN") } } };

    private static CancellationToken Stop => TestContext.Current.CancellationToken;
    private static string Read(string name) => Environment.GetEnvironmentVariable(name) ?? throw new InvalidOperationException($"Falta {name}: usa deploy/leviair-copy/run-tests.sh.");

    public override LeviairAccount Account => new(Address, Email, Read("LEVIAIR_COPY_PASSWORD"), 3);

    public static async Task<CopyPlatform> StartAsync()
    {
        (await Control.PostAsync("reset", null, Stop)).EnsureSuccessStatusCode();
        return new();
    }

    public override async Task FailAsync(string operation, params Fault[] faults)
    {
        foreach (var fault in faults) { (await Control.PostAsJsonAsync($"faults/{operation}", fault, Stop)).EnsureSuccessStatusCode(); }
    }

    public override async Task<Seen[]> SeenAsync() => (await Control.GetFromJsonAsync<Seen[]>("journal", Stop))!;
    public override ValueTask DisposeAsync() => ValueTask.CompletedTask;
}

// Un proceso que envía, con el adaptador y los plazos de verdad. Solo es ficticio el reloj de la cola, para no esperar horas.
internal sealed class Sender : IDisposable
{
    private readonly LeviairPlatform platform;
    private readonly TicketSender sender;

    public Sender(Agent agent, LeviairAccount account)
    {
        platform = new(account);
        sender = new(new TicketQueue(AsApi, agent.Device.OrganizationId, TicketSettings.HighestPerHour), platform, Clock, Logs.CreateLogger("Tickets"));
        Clock.Advance(TimeSpan.FromSeconds(2));
    }

    public TestClock Clock { get; } = new();
    public LogCapture Logs { get; } = new();
    public Task<bool> SendAsync() => sender.SendNextAsync(TestContext.Current.CancellationToken);
    public void Dispose() => platform.Dispose();
}
