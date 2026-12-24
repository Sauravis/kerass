using System.Threading.RateLimiting;
using Kerass.Core;
using Kerass.Itsm;
using Kerass.Storage;
using Npgsql;

namespace Kerass.Api;

// Lo que las rutas necesitan de fuera. Así las pruebas pueden provocar fallos sin cambiar Kerass.Core ni la base.
internal delegate ValidationResult ValidateReport(ReadOnlyMemory<byte> json);
internal delegate Task<DeviceIdentity?> AuthenticateAgent(byte[] credentialHash, CancellationToken cancellation);
internal delegate Task<SaveResult> SaveReport(byte[] credentialHash, ReadOnlyMemory<byte> json, ValidationResult validation, CancellationToken cancellation);
internal delegate Task<EnrollResult> EnrollAgent(byte[] codeHash, Guid installationId, byte[] credentialHash, CancellationToken cancellation);

internal static class AgentServices
{
    public const string ReportPolicy = "reports";
    public const string EnrollmentPolicy = "enrollment";

    public static void AddAgentServices(this IServiceCollection services, ValidateReport validate)
    {
        services.AddSingleton(validate);
        services.AddSingleton(new AgentLimits());
        services.AddSingleton<ValidationGate>();
        services.AddSingleton<DeviceLimiter>();
        services.AddSingleton<AuthenticateAgent>(provider => new AgentAccess(provider.GetRequiredService<NpgsqlDataSource>()).AuthenticateAsync);
        services.AddSingleton<EnrollAgent>(provider => new AgentAccess(provider.GetRequiredService<NpgsqlDataSource>()).EnrollAsync);
        services.AddSingleton<SaveReport>(provider => new ReportStore(
            provider.GetRequiredService<NpgsqlDataSource>(), provider.GetRequiredService<TicketSettings>().OrganizationId).SaveAsync);
        services.AddSingleton(TimeProvider.System);
        services.AddSingleton(provider =>
        {
            var configuration = provider.GetRequiredService<IConfiguration>();
            return TicketSettings.Read(key => configuration[$"Itsm:{key}"]);
        });
        services.AddHostedService<TicketWorker>();
        services.AddRateLimiter(options =>
        {
            // Una sola cuenta por ruta para todos: aquí todavía no se sabe quién pregunta, y Docker oculta su dirección.
            options.AddPolicy(ReportPolicy, context => Shared(context, limits => limits.ReportsPerWindow));
            options.AddPolicy(EnrollmentPolicy, context => Shared(context, limits => limits.EnrollmentsPerWindow));
            options.OnRejected = async (rejected, _) =>
            {
                AgentRequest.Log(rejected.HttpContext, HttpError.TooManyRequests.Code, size: 0, TimeSpan.Zero);
                await HttpError.TooManyRequests.WriteAsync(rejected.HttpContext, []);
            };
        });
    }

    private static RateLimitPartition<string> Shared(HttpContext context, Func<AgentLimits, int> requests) =>
        RateLimitPartition.GetSlidingWindowLimiter("all", _ =>
        {
            var limits = context.RequestServices.GetRequiredService<AgentLimits>();
            return limits.PerWindow(requests(limits));
        });
}
