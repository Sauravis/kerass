using System.Collections.Concurrent;
using System.Net;
using System.Text.Json;
using Microsoft.AspNetCore.Hosting.Server;
using Microsoft.AspNetCore.Hosting.Server.Features;

namespace Kerass.LeviairSimulator;

public sealed record SimulatedTicket(long Id, string Title, string Description, int CategoryId, string Type);

public enum FaultKind
{
    // Responde con un error, sin hacer nada.
    Status,
    // Corta la conexión sin hacer nada.
    CutBefore,
    // Hace su trabajo y corta la conexión: la respuesta se pierde.
    CutAfter,
    // Hace su trabajo y responde con un error.
    StatusAfter,
    // Hace su trabajo y responde algo que no se entiende.
    Garbage,
    // Hace su trabajo, pero tarda en responder.
    SlowAnswer,
    // Corta la conexión y crea el ticket más tarde.
    LateWork,
    // Olvida la sesión abierta.
    ExpireSession,
    // Cambia el token CSRF sin avisar.
    ChangeCsrf,
}

public sealed record Fault(FaultKind Kind, int Status = 500, int? RetryAfter = null, int DelayMs = 0);

// Se comporta como dice el código de LEVIAIR (commit b842aa6), con el rol "user". No es LEVIAIR: lo que aquí funciona
// habrá que comprobarlo después con el de verdad. Los tickets se guardan en un archivo y sobreviven a un reinicio; las sesiones, no.
public sealed class Simulator : IAsyncDisposable
{
    public const string Email = "kerass@ficticio.test";
    public const string Password = "clave-ficticia-del-simulador";
    public const int Category = 3;
    private const string Cookie = "leviair_dev_sid";

    private readonly WebApplication app;
    private readonly string path;
    private readonly Lock gate = new();
    private readonly List<SimulatedTicket> tickets = [];
    private readonly ConcurrentDictionary<string, string> sessions = new();
    private readonly ConcurrentDictionary<string, ConcurrentQueue<Fault>> faults = new();

    private Simulator(string path, int port, bool remoteControl)
    {
        this.path = path;
        if (File.Exists(path)) { tickets.AddRange(File.ReadLines(path).Select(line => JsonSerializer.Deserialize<SimulatedTicket>(line)!)); }

        var builder = WebApplication.CreateSlimBuilder();
        builder.Logging.ClearProviders();
        // Solo en este equipo o contenedor.
        builder.WebHost.ConfigureKestrel(options => options.Listen(IPAddress.Loopback, port));
        app = builder.Build();
        app.MapPost("/api/v1/auth/login", context => HandleAsync(context, "login", LoginAsync));
        app.MapGet("/api/v1/auth/me", context => HandleAsync(context, "me", MeAsync));
        app.MapGet("/api/v1/tickets", context => HandleAsync(context, "search", SearchAsync));
        app.MapGet("/api/v1/tickets/catalog", context => HandleAsync(context, "catalog", CatalogAsync));
        app.MapPost("/api/v1/tickets", context => HandleAsync(context, "create", CreateAsync));
        if (remoteControl)
        {
            app.MapGet("/simulator/tickets", () => Tickets);
            app.MapPost("/simulator/faults/{operation}", (string operation, Fault fault) => Fail(operation, fault));
        }
    }

    // Peticiones recibidas, en orden: "login", "me", "search", "catalog" y "create".
    public ConcurrentQueue<string> Requests { get; } = new();
    // Peticiones que LEVIAIR no admitiría y que tampoco se han pedido como fallo: delatan un defecto del adaptador.
    public ConcurrentQueue<string> Mistakes { get; } = new();
    public string? AcceptedPassword { get; set; } = Password;
    public Uri Address => new(app.Services.GetRequiredService<IServer>().Features.Get<IServerAddressesFeature>()!.Addresses.Single());
    public IReadOnlyList<SimulatedTicket> Tickets { get { lock (gate) { return [.. tickets]; } } }

    public static async Task<Simulator> StartAsync(string path, int port = 0, bool remoteControl = false)
    {
        var simulator = new Simulator(path, port, remoteControl);
        await simulator.app.StartAsync();
        return simulator;
    }

    // El próximo fallo de una operación. Varios se usan en orden, uno por petición.
    public void Fail(string operation, params Fault[] next)
    {
        foreach (var fault in next) { faults.GetOrAdd(operation, _ => new()).Enqueue(fault); }
    }

    public Task WaitForShutdownAsync() => app.WaitForShutdownAsync();

    public async ValueTask DisposeAsync()
    {
        await app.StopAsync(new CancellationToken(canceled: true));
        await app.DisposeAsync();
    }

    private sealed record Answer(int Status, object? Body);

    private static Answer Error(int status, string code) => new(status, new { error = new { code, message = "Mensaje ficticio." } });

    private async Task HandleAsync(HttpContext context, string operation, Func<HttpContext, Task<Answer>> work)
    {
        Requests.Enqueue(operation);
        var fault = faults.TryGetValue(operation, out var queue) && queue.TryDequeue(out var next) ? next : null;
        switch (fault?.Kind)
        {
            case FaultKind.Status: await WriteAsync(context, Error(fault.Status, "too_many_attempts"), fault.RetryAfter); return;
            case FaultKind.CutBefore: context.Abort(); return;
            case FaultKind.ExpireSession: sessions.Clear(); break;
            case FaultKind.ChangeCsrf: foreach (var session in sessions.Keys) { sessions[session] = NewSecret(); } break;
        }

        if (fault?.Kind == FaultKind.LateWork)
        {
            // Se lee ahora: después de cortar ya no hay petición.
            var ticket = await ReadTicketAsync(context);
            _ = Task.Run(async () => { await Task.Delay(fault.DelayMs); Save(ticket!); });
            context.Abort();
            return;
        }

        var answer = await work(context);
        switch (fault?.Kind)
        {
            case FaultKind.CutAfter: context.Abort(); return;
            case FaultKind.StatusAfter: await WriteAsync(context, Error(fault.Status, "server_error")); return;
            case FaultKind.Garbage: context.Response.StatusCode = answer.Status; await context.Response.WriteAsync("<html>"); return;
            case FaultKind.SlowAnswer: await Task.Delay(fault.DelayMs); break;
        }
        if (fault is null && answer.Status >= 400) { Mistakes.Enqueue($"{operation}: {answer.Status}"); }
        await WriteAsync(context, answer);
    }

    private static async Task WriteAsync(HttpContext context, Answer answer, int? retryAfter = null)
    {
        if (retryAfter is not null) { context.Response.Headers.RetryAfter = retryAfter.ToString(); }
        context.Response.StatusCode = answer.Status;
        await context.Response.WriteAsJsonAsync(answer.Body);
    }

    private async Task<Answer> LoginAsync(HttpContext context)
    {
        if (!context.Request.HasJsonContentType()) { return Error(415, "unsupported_media_type"); }
        using var body = await JsonDocument.ParseAsync(context.Request.Body);
        if (Text(body.RootElement, "email") != Email || Text(body.RootElement, "password") != AcceptedPassword) { return Error(401, "invalid_credentials"); }
        var (session, token) = (NewSecret(), NewSecret());
        sessions[session] = token;
        context.Response.Cookies.Append(Cookie, session, new() { HttpOnly = true, SameSite = SameSiteMode.Lax, Path = "/" });
        return new(200, new { data = new { user = new { id = 7 }, csrfToken = token } });
    }

    private Task<Answer> MeAsync(HttpContext context) => Task.FromResult(TokenOf(context) is { } token
        ? new Answer(200, new { data = new { user = new { id = 7 }, csrfToken = token } })
        : Error(401, "unauthenticated"));

    // LEVIAIR busca con LIKE en el título, sin distinguir mayúsculas, y muestra solo lo que el usuario ha creado.
    private Task<Answer> SearchAsync(HttpContext context)
    {
        if (TokenOf(context) is null) { return Task.FromResult(Error(401, "unauthenticated")); }
        var search = context.Request.Query["search"].ToString().Trim();
        var found = Tickets.Where(ticket => ticket.Title.Contains(search[..Math.Min(search.Length, 100)], StringComparison.OrdinalIgnoreCase)).Reverse().ToList();
        return Task.FromResult(new Answer(200, new { data = found.Take(100).Select(View), meta = new { page = 1, perPage = 100, total = found.Count } }));
    }

    private Task<Answer> CatalogAsync(HttpContext context) => Task.FromResult(TokenOf(context) is null ? Error(401, "unauthenticated")
        : new Answer(200, new { data = new { categories = new[] { new { id = 1, name = "Otra" }, new { id = Category, name = "Ficticia" } }, groups = Array.Empty<object>() } }));

    private async Task<Answer> CreateAsync(HttpContext context)
    {
        if (TokenOf(context) is not { } token) { return Error(401, "session_expired"); }
        if (!context.Request.HasJsonContentType()) { return Error(415, "unsupported_media_type"); }
        if (context.Request.Headers["X-CSRF-Token"] != token) { return Error(403, "csrf_token_invalid"); }
        return await ReadTicketAsync(context) is { } ticket ? new(201, new { data = View(Save(ticket)) }) : Error(422, "validation_error");
    }

    // Con el rol "user" solo se admiten estos cuatro campos.
    private static async Task<SimulatedTicket?> ReadTicketAsync(HttpContext context)
    {
        using var body = await JsonDocument.ParseAsync(context.Request.Body);
        var ticket = body.RootElement;
        var (title, description) = (Text(ticket, "title"), Text(ticket, "description"));
        return ticket.EnumerateObject().All(field => field.Name is "type" or "title" or "description" or "categoryId")
            && Text(ticket, "type") == "incident" && title is { Length: > 0 and <= 200 } && description is { Length: > 0 and <= 10_000 }
            && ticket.TryGetProperty("categoryId", out var category) && category.TryGetInt32(out var id) && id == Category
            ? new(0, title, description, id, "incident") : null;
    }

    private SimulatedTicket Save(SimulatedTicket ticket)
    {
        lock (gate)
        {
            var saved = ticket with { Id = tickets.Count + 1 };
            // Primero el archivo: un ticket confirmado no puede perderse.
            File.AppendAllText(path, JsonSerializer.Serialize(saved) + "\n");
            tickets.Add(saved);
            return saved;
        }
    }

    private string? TokenOf(HttpContext context) =>
        context.Request.Cookies.TryGetValue(Cookie, out var session) && sessions.TryGetValue(session, out var token) ? token : null;

    private static object View(SimulatedTicket ticket) => new { id = ticket.Id, code = $"INC-{ticket.Id:D5}", type = ticket.Type, title = ticket.Title, status = "new" };

    private static string? Text(JsonElement parent, string name) =>
        parent.ValueKind == JsonValueKind.Object && parent.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    private static string NewSecret() => Guid.NewGuid().ToString("N");
}

// Como programa aparte, para probar reinicios completos: Kerass.LeviairSimulator <archivo> <puerto>
public static class SimulatorProgram
{
    public static async Task Main(string[] args)
    {
        await using var simulator = await Simulator.StartAsync(args[0], int.Parse(args[1]), remoteControl: true);
        Console.WriteLine("Simulador de LEVIAIR en marcha.");
        await simulator.WaitForShutdownAsync();
    }
}
