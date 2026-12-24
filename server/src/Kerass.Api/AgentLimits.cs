using System.Threading.RateLimiting;
using Kerass.Storage;

namespace Kerass.Api;

// Valores fijos del servicio. No se leen de la configuración: solo las pruebas los sustituyen.
internal sealed record AgentLimits
{
    public TimeSpan Window { get; init; } = TimeSpan.FromMinutes(1);
    // Entre todos los equipos, y antes de saber quién es: protege la base de datos.
    public int ReportsPerWindow { get; init; } = 600;
    public int EnrollmentsPerWindow { get; init; } = 10;
    // De cada equipo, ya identificado: uno averiado no deja sin servicio a los demás.
    public int DeviceReportsPerWindow { get; init; } = 60;
    public int DeviceParallelReports { get; init; } = 4;
    public int ParallelValidations { get; init; } = 4;
    public TimeSpan ValidationWait { get; init; } = TimeSpan.FromSeconds(2);
    public TimeSpan BodyTimeout { get; init; } = TimeSpan.FromSeconds(30);

    // La ventana avanza en 60 tramos, de segundo en segundo: no admite una ráfaga doble al cambiar de minuto.
    public SlidingWindowRateLimiterOptions PerWindow(int requests) => new() { PermitLimit = requests, Window = Window, SegmentsPerWindow = 60 };
}

// Cupo de cada equipo. La clave sale de la credencial, así que nadie puede inventar equipos para gastar memoria.
internal sealed class DeviceLimiter(AgentLimits limits) : IDisposable
{
    // Primero los envíos simultáneos: rechazar uno por eso no gasta cupo del minuto.
    private readonly PartitionedRateLimiter<Guid> limiter = PartitionedRateLimiter.CreateChained(
        PartitionedRateLimiter.Create<Guid, Guid>(device => RateLimitPartition.GetConcurrencyLimiter(device,
            _ => new() { PermitLimit = limits.DeviceParallelReports })),
        PartitionedRateLimiter.Create<Guid, Guid>(device => RateLimitPartition.GetSlidingWindowLimiter(device,
            _ => limits.PerWindow(limits.DeviceReportsPerWindow))));

    // Hay que soltarlo al terminar la petición.
    public RateLimitLease Enter(DeviceIdentity device) => limiter.AttemptAcquire(device.DeviceId);

    public void Dispose() => limiter.Dispose();
}
