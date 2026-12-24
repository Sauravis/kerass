using Microsoft.Extensions.Diagnostics.HealthChecks;
using Npgsql;

namespace Kerass.Api;

// Comprueba que la base responde y que tiene las tablas. Sin indicar organización no se ve ninguna fila: no lee datos.
internal sealed class DatabaseCheck(IServiceProvider services) : IHealthCheck
{
    public const string Name = "database";

    // Quien pregunta necesita una respuesta rápida, aunque la base no conteste.
    private static readonly TimeSpan Limit = TimeSpan.FromSeconds(2);

    public async Task<HealthCheckResult> CheckHealthAsync(HealthCheckContext context, CancellationToken cancellationToken = default)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        limit.CancelAfter(Limit);
        try
        {
            // Se pide aquí y no en el constructor: una configuración incorrecta también debe dar 503.
            var database = services.GetRequiredService<NpgsqlDataSource>();
            // Npgsql no atiende la cancelación mientras conecta. WaitAsync deja de esperar; el intento termina solo, con su propio plazo.
            await QueryAsync(database, limit.Token).WaitAsync(limit.Token);
            return HealthCheckResult.Healthy();
        }
        // La excepción no se adjunta: ASP.NET Core la registraría, con el nombre del servidor y de la cuenta.
        catch (Exception) when (!cancellationToken.IsCancellationRequested) { return HealthCheckResult.Unhealthy(); }
    }

    private static async Task QueryAsync(NpgsqlDataSource database, CancellationToken cancellation)
    {
        await using var command = database.CreateCommand("SELECT 1 FROM reports LIMIT 1");
        await command.ExecuteNonQueryAsync(cancellation);
    }
}
