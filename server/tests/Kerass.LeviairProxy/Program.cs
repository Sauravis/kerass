using System.Collections.Concurrent;
using System.Net;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using Kerass.LeviairSimulator;

// Recibe HTTPS de KERASS y lo pasa por HTTP a la copia de LEVIAIR. No es un proxy genérico: el destino es fijo y solo pasan
// cuatro operaciones, con los parámetros y las cabeceras que hacen falta. Lo demás se responde aquí, sin reenviarlo.
// Cuando una prueba lo pide, avería la siguiente petición de una operación.
const string Upstream = "http://nginx";
const int Https = 8443, Untrusted = 8444, Control = 9100;

var token = Environment.GetEnvironmentVariable("PROXY_CONTROL_TOKEN") is { Length: >= 32 } value ? value : throw new InvalidOperationException("Falta PROXY_CONTROL_TOKEN.");
var operations = new Dictionary<(string Method, string Path), (string Name, string[] Query)>
{
    [("POST", "/api/v1/auth/login")] = ("login", []),
    [("GET", "/api/v1/auth/me")] = ("me", []),
    [("GET", "/api/v1/tickets")] = ("search", ["perPage", "search"]),
    [("POST", "/api/v1/tickets")] = ("create", []),
};
string[] requestHeaders = ["Cookie", "X-CSRF-Token"], responseHeaders = ["Set-Cookie", "Retry-After"];

var faults = new ConcurrentDictionary<string, ConcurrentQueue<Fault>>();
var journal = new ConcurrentQueue<Entry>();
using var client = new HttpClient(new SocketsHttpHandler { AllowAutoRedirect = false, UseCookies = false, UseProxy = false, PooledConnectionLifetime = TimeSpan.Zero })
{
    // LEVIAIR corta a los 60 segundos.
    Timeout = TimeSpan.FromSeconds(70),
};

var builder = WebApplication.CreateSlimBuilder(args);
builder.Logging.ClearProviders();
builder.WebHost.UseKestrelHttpsConfiguration().ConfigureKestrel(options =>
{
    options.AddServerHeader = false;
    options.Limits.MaxRequestBodySize = 64 * 1024;
    options.ListenAnyIP(Https, listen => listen.UseHttps(X509Certificate2.CreateFromPemFile("/certificates/proxy.pem", "/certificates/proxy.key")));
    // El mismo servicio con un certificado en el que nadie confía: KERASS debe negarse a usarlo.
    options.ListenAnyIP(Untrusted, listen => listen.UseHttps(NewCertificate()));
    options.ListenAnyIP(Control);
});
var app = builder.Build();
app.Run(context => context.Connection.LocalPort == Control ? ControlAsync(context) : ForwardAsync(context));
await app.StartAsync();
Console.WriteLine("Intermediario en marcha.");
await app.WaitForShutdownAsync();

async Task ForwardAsync(HttpContext context)
{
    var request = context.Request;
    // Se compara la ruta tal como llegó, sin normalizar.
    var target = context.Features.Get<Microsoft.AspNetCore.Http.Features.IHttpRequestFeature>()!.RawTarget;
    if (!operations.TryGetValue((request.Method, target.Split('?')[0]), out var operation) || request.Query.Keys.Except(operation.Query).Any())
    {
        journal.Enqueue(new("blocked", 0, [], []));
        await WriteAsync(context, 404, "blocked_by_proxy");
        return;
    }

    // Se lee entera antes de averiar nada: después de cortar ya no hay petición.
    using var memory = new MemoryStream();
    await request.Body.CopyToAsync(memory);
    var body = memory.ToArray();
    var fault = faults.TryGetValue(operation.Name, out var queue) && queue.TryDequeue(out var next) ? next : null;

    // Se apuntan nombres de campos y cabeceras, nunca sus valores.
    void Note(int status) => journal.Enqueue(new(operation.Name, status, Fields(body), [.. request.Headers.Keys.Order(StringComparer.Ordinal)]));

    switch (fault?.Kind)
    {
        case FaultKind.Status: Note(0); await WriteAsync(context, fault.Status, "injected", fault.RetryAfter); return;
        case FaultKind.CutBefore: Note(0); context.Abort(); return;
        case FaultKind.LateWork:
            var copy = NewRequest(request, target, body, null);
            Note(0);
            _ = Task.Run(async () => { await Task.Delay(fault.DelayMs); using var late = await client.SendAsync(copy); });
            context.Abort();
            return;
    }

    try
    {
        // Sin el aviso de cancelación de KERASS: si se marcha, LEVIAIR termina igualmente su trabajo, como en la realidad.
        using var response = await client.SendAsync(NewRequest(request, target, body, fault?.Kind));
        var answer = await response.Content.ReadAsByteArrayAsync();
        Note((int)response.StatusCode);
        switch (fault?.Kind)
        {
            case FaultKind.CutAfter: context.Abort(); return;
            case FaultKind.StatusAfter: await WriteAsync(context, fault.Status, "injected"); return;
            case FaultKind.SlowAnswer: await Task.Delay(fault.DelayMs); break;
        }
        context.Response.StatusCode = (int)response.StatusCode;
        foreach (var name in responseHeaders) { if (response.Headers.TryGetValues(name, out var values)) { context.Response.Headers[name] = values.ToArray(); } }
        context.Response.ContentType = response.Content.Headers.ContentType?.ToString();
        await context.Response.Body.WriteAsync(fault?.Kind == FaultKind.Garbage ? "<html>"u8.ToArray() : answer);
    }
    catch (HttpRequestException) { Note(502); await WriteAsync(context, 502, "copy_unreachable"); }
}

HttpRequestMessage NewRequest(HttpRequest request, string target, byte[] body, FaultKind? fault)
{
    var copy = new HttpRequestMessage(new(request.Method), Upstream + target);
    foreach (var name in requestHeaders)
    {
        // Sin la cookie, LEVIAIR no reconoce la sesión; con otro token, rechaza la petición. Las respuestas son las suyas.
        if (name == "Cookie" && fault == FaultKind.ExpireSession) { continue; }
        if (request.Headers.TryGetValue(name, out var values)) { copy.Headers.TryAddWithoutValidation(name, name == "X-CSRF-Token" && fault == FaultKind.ChangeCsrf ? new string('0', 64) : values.ToString()); }
    }
    if (body.Length > 0)
    {
        copy.Content = new ByteArrayContent(body);
        copy.Content.Headers.TryAddWithoutValidation("Content-Type", request.ContentType);
    }
    return copy;
}

// Órdenes de las pruebas, en otro puerto y con una clave.
async Task ControlAsync(HttpContext context)
{
    if (!CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(context.Request.Headers["X-Control-Token"].ToString()), Encoding.UTF8.GetBytes(token))) { context.Response.StatusCode = 401; return; }
    switch (context.Request.Method, context.Request.Path.Value!.Split('/'))
    {
        case ("GET", ["", "journal"]): await context.Response.WriteAsJsonAsync(journal.ToArray()); break;
        case ("POST", ["", "reset"]): journal.Clear(); faults.Clear(); break;
        case ("POST", ["", "faults", var operation]): faults.GetOrAdd(operation, _ => new()).Enqueue((await context.Request.ReadFromJsonAsync<Fault>())!); break;
        default: context.Response.StatusCode = 404; break;
    }
}

static async Task WriteAsync(HttpContext context, int status, string code, int? retryAfter = null)
{
    if (retryAfter is not null) { context.Response.Headers.RetryAfter = retryAfter.ToString(); }
    context.Response.StatusCode = status;
    await context.Response.WriteAsJsonAsync(new { error = new { code, message = "Respuesta del intermediario de pruebas." } });
}

static string[] Fields(byte[] body)
{
    if (body.Length == 0) { return []; }
    using var json = JsonDocument.Parse(body);
    return [.. json.RootElement.EnumerateObject().Select(field => field.Name)];
}

static X509Certificate2 NewCertificate()
{
    using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
    var request = new CertificateRequest("CN=leviair-copia", key, HashAlgorithmName.SHA256);
    var names = new SubjectAlternativeNameBuilder();
    names.AddDnsName("leviair-copia");
    request.CertificateExtensions.Add(names.Build());
    return request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(30));
}

// Status es lo que respondió LEVIAIR; 0 si la petición no llegó.
internal sealed record Entry(string Operation, int Status, string[] Fields, string[] Headers);
