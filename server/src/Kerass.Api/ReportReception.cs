using System.Diagnostics;
using System.Threading.RateLimiting;
using Kerass.Core;
using Microsoft.Extensions.Primitives;
using Microsoft.Net.Http.Headers;

namespace Kerass.Api;

// La API solo necesita "algo que valide bytes". Así las pruebas pueden provocar fallos sin cambiar Kerass.Core.
internal delegate ValidationResult ValidateReport(ReadOnlyMemory<byte> json);

// Valores fijos del servicio. No se leen de la configuración: solo las pruebas los sustituyen.
internal sealed record ReceptionLimits
{
    public int RequestsPerWindow { get; init; } = 60;
    public TimeSpan Window { get; init; } = TimeSpan.FromMinutes(1);
    public int ParallelValidations { get; init; } = 4;
    public TimeSpan ValidationWait { get; init; } = TimeSpan.FromSeconds(2);
    public TimeSpan BodyTimeout { get; init; } = TimeSpan.FromSeconds(30);
}

// Ruta provisional (D-39): valida un informe y no lo guarda. La definitiva llegará con la base de datos.
internal static class ReportReception
{
    public const string Route = "/api/v1/agent/reports/validate";
    private const string RateLimitPolicy = "reports";

    public static void AddReportReception(this IServiceCollection services, ValidateReport validate)
    {
        services.AddSingleton(validate);
        services.AddSingleton(new ReceptionLimits());
        services.AddSingleton<ValidationGate>();
        services.AddRateLimiter(options =>
        {
            // Una sola cuenta para todos: sin identidad, no se puede saber qué equipo envía cada petición.
            // La ventana avanza en 60 tramos, de segundo en segundo: no admite una ráfaga doble al cambiar de minuto.
            options.AddPolicy(RateLimitPolicy, context => RateLimitPartition.GetSlidingWindowLimiter("all", _ =>
            {
                var limits = context.RequestServices.GetRequiredService<ReceptionLimits>();
                return new() { PermitLimit = limits.RequestsPerWindow, Window = limits.Window, SegmentsPerWindow = 60 };
            }));
            options.OnRejected = async (rejected, _) =>
            {
                Log(rejected.HttpContext, HttpError.TooManyRequests.Code, size: 0, TimeSpan.Zero);
                await HttpError.TooManyRequests.WriteAsync(rejected.HttpContext, []);
            };
        });
    }

    // Última red, por si falla el propio envío de una respuesta. Sin ella, Kestrel registraría el mensaje de la excepción.
    public static void UseFailureGuard(this IApplicationBuilder app) => app.Use(async (context, next) =>
    {
        try { await next(context); }
        catch (Exception error)
        {
            LogFailure(context, error, size: 0, TimeSpan.Zero);
            context.Abort();
        }
    });

    public static void MapReportReception(this IEndpointRouteBuilder app) =>
        app.MapPost(Route, HandleAsync).RequireRateLimiting(RateLimitPolicy);

    private static async Task HandleAsync(HttpContext context)
    {
        var start = Stopwatch.GetTimestamp();
        var size = 0;
        HttpError? error;
        IReadOnlyList<ReportError> details = [];
        try
        {
            if (IsPlainJson(context.Request))
            {
                var limits = context.RequestServices.GetRequiredService<ReceptionLimits>();
                var body = await RequestBody.ReadAsync(context, limits.BodyTimeout);
                size = body.Bytes.Length;
                if (body.ClientClosed)
                {
                    // Ya no hay nadie a quien responder.
                    Log(context, "client_closed", size, Stopwatch.GetElapsedTime(start));
                    return;
                }
                error = body.Error;
                if (error is null)
                {
                    var gate = context.RequestServices.GetRequiredService<ValidationGate>();
                    var result = await gate.TryValidateAsync(body.Bytes, context.RequestAborted);
                    details = result?.Errors ?? [];
                    // Kerass.Core se detiene en el primer paso que falla: todos los errores son de la misma categoría.
                    error = result is null ? HttpError.Busy : details.Count > 0 ? HttpError.For(details[0].Kind) : null;
                }
            }
            else { error = HttpError.UnsupportedMediaType; }
        }
        // Se ha ido mientras esperaba turno para validar.
        catch (OperationCanceledException) when (context.RequestAborted.IsCancellationRequested)
        {
            Log(context, "client_closed", size, Stopwatch.GetElapsedTime(start));
            return;
        }
        catch (Exception failure)
        {
            LogFailure(context, failure, size, Stopwatch.GetElapsedTime(start));
            await HttpError.Unexpected.WriteAsync(context, []);
            return;
        }

        Log(context, error?.Code ?? "valid", size, Stopwatch.GetElapsedTime(start));
        if (error is null) { await context.Response.WriteAsJsonAsync(new { status = "valid", stored = false }); }
        else { await error.WriteAsync(context, details); }
    }

    // Solo application/json, en UTF-8 y sin comprimir. Que los bytes sean UTF-8 de verdad lo comprueba Kerass.Core.
    private static bool IsPlainJson(HttpRequest request) =>
        StringValues.IsNullOrEmpty(request.Headers.ContentEncoding)
        && MediaTypeHeaderValue.TryParse(request.ContentType, out var type)
        && type.MediaType.Equals("application/json", StringComparison.OrdinalIgnoreCase)
        && (!type.Charset.HasValue || HeaderUtilities.RemoveQuotes(type.Charset).Equals("utf-8", StringComparison.OrdinalIgnoreCase));

    // Lo único que se registra de una petición. Size son los bytes leídos, no los anunciados.
    private static void Log(HttpContext context, string result, int size, TimeSpan duration) => Logger(context).LogInformation(
        "Informe: resultado {Result}, {Size} bytes, {Duration} ms", result, size, (long)duration.TotalMilliseconds);

    // De un fallo se añaden el tipo de excepción y el primer método de KERASS implicado: son nombres del código.
    // El mensaje no se registra nunca, porque podría citar el informe.
    private static void LogFailure(HttpContext context, Exception failure, int size, TimeSpan duration)
    {
        var methods = new StackTrace(failure).GetFrames().Select(frame => frame.GetMethod()).Where(method => method is not null).ToList();
        var method = methods.Find(method => method!.DeclaringType?.Namespace?.StartsWith("Kerass", StringComparison.Ordinal) == true)
            ?? methods.FirstOrDefault();
        Logger(context).LogError("Informe: resultado {Result}, {Size} bytes, {Duration} ms, causa {Type} en {Class}.{Method}",
            HttpError.Unexpected.Code, size, (long)duration.TotalMilliseconds, failure.GetType().Name, method?.DeclaringType?.FullName, method?.Name);
    }

    private static ILogger Logger(HttpContext context) =>
        context.RequestServices.GetRequiredService<ILoggerFactory>().CreateLogger("Kerass.Api.Reports");
}
