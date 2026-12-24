using System.Security.Authentication;
using Kerass.Api;
using Kerass.Core;
using Microsoft.AspNetCore.Diagnostics.HealthChecks;
using Microsoft.AspNetCore.Routing;
using Npgsql;

var builder = WebApplication.CreateBuilder(args);

builder.WebHost.ConfigureKestrel(options =>
{
    // No anunciar en cada respuesta qué servidor web se usa.
    options.AddServerHeader = false;
    options.ConfigureHttpsDefaults(https => https.SslProtocols = SslProtocols.Tls12 | SslProtocols.Tls13);
    // Primera barrera de tamaño. La segunda está en RequestBody.
    options.Limits.MaxRequestBodySize = ReportLimits.MaxBytes;
    // Sin esto, bastaría con abrir conexiones y no terminar nunca de pedir nada: el cupo solo cuenta peticiones.
    options.Limits.MaxConcurrentConnections = 100;
    options.Limits.RequestHeadersTimeout = TimeSpan.FromSeconds(10);
    // El plazo anterior empieza con el primer byte; este cubre las conexiones que no envían ninguno.
    options.Limits.KeepAliveTimeout = TimeSpan.FromSeconds(10);
});
// compose.yaml da 10 segundos antes de forzar el cierre: hay que terminar antes.
builder.Services.Configure<HostOptions>(options => options.ShutdownTimeout = TimeSpan.FromSeconds(5));
builder.Services.AddSingleton(services => NpgsqlDataSource.Create(
    services.GetRequiredService<IConfiguration>().GetConnectionString("Kerass") ?? throw new InvalidOperationException("Falta ConnectionStrings:Kerass.")));
builder.Services.AddHealthChecks().AddCheck<DatabaseCheck>(DatabaseCheck.Name);

// El validador se crea aquí, una sola vez: si no puede cargar el esquema, el servicio no arranca.
builder.Services.AddAgentServices(new ReportValidator().Validate);

var app = builder.Build();

app.UseFailureGuard();
app.UseRateLimiter();

// "live" solo indica que el programa está en marcha: no consulta nada externo (Predicate = false).
// Sin la restricción a GET, esta ruta aceptaría cualquier método HTTP.
app.MapHealthChecks("/health/live", new HealthCheckOptions { Predicate = _ => false })
    .WithMetadata(new HttpMethodMetadata([HttpMethods.Get]));

// "ready" indica si puede trabajar: 503 si la base de datos no responde.
app.MapHealthChecks("/health/ready", new HealthCheckOptions { Predicate = check => check.Name == DatabaseCheck.Name })
    .WithMetadata(new HttpMethodMetadata([HttpMethods.Get]));

app.MapEnrollment();
app.MapReportReception();

app.Run();
