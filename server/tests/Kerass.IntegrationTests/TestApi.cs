using System.Collections.Concurrent;
using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using Kerass.Api;
using Kerass.Storage;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Xunit;

namespace Kerass.IntegrationTests;

// La API real, con sus límites o su validador sustituidos cuando una prueba lo necesita, y sus registros capturados.
// Sin base de datos, acepta cualquier credencial y no guarda nada: esas pruebas tratan de HTTP. AgentApiTests usa la base real.
// El cupo de peticiones es alto salvo que se pida otro, para que las pruebas no lo agoten.
internal sealed class TestApi(AgentLimits? limits = null, ValidateReport? validate = null, Action<IApplicationBuilder>? before = null, string? database = null, (string Certificate, string Key)? https = null, SaveReport? save = null, IReadOnlyDictionary<string, string>? itsm = null) : WebApplicationFactory<Program>
{
    public static readonly AgentLimits ManyRequests = new()
    {
        ReportsPerWindow = 100_000,
        EnrollmentsPerWindow = 100_000,
        DeviceReportsPerWindow = 100_000,
        DeviceParallelReports = 1_000,
    };

    // Tiene la forma correcta, pero no existe en ninguna base.
    public static readonly string Credential = "kerass_agent_" + new string('A', 43);

    public LogCapture Logs { get; } = new();

    protected override void ConfigureWebHost(IWebHostBuilder builder) => builder
        .UseSetting("ConnectionStrings:Kerass", database)
        .UseSetting("Kestrel:Certificates:Default:Path", https?.Certificate)
        .UseSetting("Kestrel:Certificates:Default:KeyPath", https?.Key)
        .Also(host => { foreach (var (key, value) in itsm ?? new Dictionary<string, string>()) { host.UseSetting("Itsm:" + key, value); } })
        .ConfigureLogging(logging => logging.AddProvider(Logs))
        .ConfigureTestServices(services =>
        {
            services.AddSingleton(limits ?? ManyRequests);
            if (database is null)
            {
                var device = new DeviceIdentity(Guid.NewGuid(), Guid.NewGuid());
                services.AddSingleton<AuthenticateAgent>((_, _) => Task.FromResult<DeviceIdentity?>(device));
                services.AddSingleton<SaveReport>((_, _, _, _) => Task.FromResult(SaveResult.Saved));
            }
            if (save is not null) { services.AddSingleton(save); }
            if (validate is not null) { services.AddSingleton(validate); }
            if (before is not null) { services.AddSingleton<IStartupFilter>(new Before(before)); }
        });

    // Con candado: si varios hilos crean a la vez el primer cliente, cada uno arranca su propia copia de la API.
    public HttpClient NewClient()
    {
        lock (Logs) { return CreateClient(new() { AllowAutoRedirect = false, HandleCookies = false }); }
    }

    public async Task<Answer> SendAsync(HttpContent content, string query = "", string? authorization = null, string route = ReportReception.Route)
    {
        // Sin redirecciones ni cookies: ese paso intermedio copia el cuerpo y añade su tamaño.
        using var client = NewClient();
        using var request = new HttpRequestMessage(HttpMethod.Post, route + query) { Content = content };
        request.Headers.TryAddWithoutValidation("Authorization", authorization ?? "Bearer " + Credential);
        using var response = await client.SendAsync(request, TestContext.Current.CancellationToken);
        return new(response.StatusCode, response.Content.Headers.ContentType?.MediaType, response.Headers.RetryAfter?.Delta,
            await response.Content.ReadAsStringAsync(TestContext.Current.CancellationToken));
    }

    // Ejecuta algo antes que la API, por ejemplo para averiar el cuerpo o la respuesta.
    private sealed class Before(Action<IApplicationBuilder> before) : IStartupFilter
    {
        public Action<IApplicationBuilder> Configure(Action<IApplicationBuilder> next) => app => { before(app); next(app); };
    }

    public Task<Answer> SendAsync(string json) => SendAsync(Json(Encoding.UTF8.GetBytes(json)));

    public static ByteArrayContent Json(byte[] bytes, string contentType = "application/json")
    {
        var content = new ByteArrayContent(bytes);
        content.Headers.ContentType = MediaTypeHeaderValue.Parse(contentType);
        return content;
    }
}

internal static class HostExtensions
{
    public static IWebHostBuilder Also(this IWebHostBuilder host, Action<IWebHostBuilder> change)
    {
        change(host);
        return host;
    }
}

internal sealed record Answer(HttpStatusCode Status, string? ContentType, TimeSpan? RetryAfter, string Body)
{
    public JsonElement Json => JsonDocument.Parse(Body).RootElement;
    public string? Code => Json.GetProperty("code").GetString();
}

internal sealed class LogCapture : ILoggerProvider
{
    public ConcurrentQueue<string> All { get; } = new();

    // Solo los de la ruta de informes.
    public string[] Reports => [.. All.Where(line => line.StartsWith("Kerass.Api.Reports|", StringComparison.Ordinal))];

    public async Task<string[]> WaitForReportAsync()
    {
        for (var i = 0; i < 200 && Reports.Length == 0; i++) { await Task.Delay(50, TestContext.Current.CancellationToken); }
        return Reports;
    }

    public ILogger CreateLogger(string categoryName) => new Logger(categoryName, All);

    public void Dispose() { }

    private sealed class Logger(string category, ConcurrentQueue<string> lines) : ILogger
    {
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;
        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter) =>
            lines.Enqueue($"{category}|{logLevel}|{formatter(state, exception)}|{exception}");
    }
}

internal static class Samples
{
    private static readonly string Contracts = Environment.GetEnvironmentVariable("KERASS_CONTRACTS_DIR")
        ?? throw new InvalidOperationException("Falta KERASS_CONTRACTS_DIR: ejecuta las pruebas con Docker Compose.");

    public static TheoryData<string> Names(string folder) =>
        [.. Directory.GetFiles(Path.Combine(Contracts, folder), "*.json").Select(file => Path.GetFileNameWithoutExtension(file)).Order()];

    public static byte[] Bytes(string folder, string name) => File.ReadAllBytes(Path.Combine(Contracts, folder, name + ".json"));

    // Un informe válido del tamaño pedido: se completa con espacios, que JSON permite al final.
    public static byte[] Padded(int size)
    {
        var padded = new byte[size];
        Array.Fill(padded, (byte)' ');
        Bytes("examples", "report-ok").CopyTo(padded, 0);
        return padded;
    }
}
