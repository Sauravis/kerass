using Microsoft.AspNetCore.Diagnostics.HealthChecks;
using Microsoft.AspNetCore.Routing;

var builder = WebApplication.CreateBuilder(args);

// No anunciar en cada respuesta qué servidor web se usa.
builder.WebHost.ConfigureKestrel(options => options.AddServerHeader = false);
builder.Services.AddHealthChecks();

var app = builder.Build();

// "live" solo indica que el programa está en marcha: no consulta nada externo (Predicate = false).
// Sin la restricción a GET, esta ruta aceptaría cualquier método HTTP.
app.MapHealthChecks("/health/live", new HealthCheckOptions { Predicate = _ => false })
    .WithMetadata(new HttpMethodMetadata([HttpMethods.Get]));

app.Run();
