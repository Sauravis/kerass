using System.Diagnostics;
using Kerass.Core;
using Microsoft.Extensions.Primitives;
using Microsoft.Net.Http.Headers;
using Npgsql;

namespace Kerass.Api;

// Cómo aparece cada ruta en los registros.
internal sealed record AgentOperation(string Category, string Label)
{
    public static readonly AgentOperation Report = new("Kerass.Api.Reports", "Informe");
    public static readonly AgentOperation Enrollment = new("Kerass.Api.Enrollment", "Alta");
    private static readonly AgentOperation Other = new("Kerass.Api.Requests", "Petición");

    public static AgentOperation Of(HttpContext context) => context.GetEndpoint()?.Metadata.GetMetadata<AgentOperation>() ?? Other;
}

// Respuesta de una ruta. Result es lo que se registra; Body, lo que recibe el agente si todo va bien.
internal sealed record Reply(string Result, int Status, object? Body, HttpError? Error = null, IReadOnlyList<ReportError>? Details = null)
{
    // Ya no hay nadie a quien responder.
    public static readonly Reply ClientClosed = new("client_closed", 0, null);

    public static implicit operator Reply(HttpError error) => new(error.Code, error.Status, null, error);
}

// Lo común a las rutas de los agentes: responder, registrar y tratar los fallos.
internal static class AgentRequest
{
    // Size: bytes leídos hasta el momento, no los anunciados.
    internal sealed class Progress { public int Size { get; set; } }

    public static async Task RunAsync(HttpContext context, Func<HttpContext, Progress, Task<Reply>> handle)
    {
        var start = Stopwatch.GetTimestamp();
        var progress = new Progress();
        Reply reply;
        try { reply = await handle(context, progress); }
        catch (OperationCanceledException) when (context.RequestAborted.IsCancellationRequested) { reply = Reply.ClientClosed; }
        // Antes de confirmar no se ha guardado nada, y después repetir no duplica: el agente puede volver a enviarlo.
        catch (Exception failure) when (IsDatabaseDown(failure)) { reply = HttpError.DatabaseUnavailable; }
        catch (Exception failure)
        {
            LogFailure(context, failure, progress.Size, Stopwatch.GetElapsedTime(start));
            await HttpError.Unexpected.WriteAsync(context, []);
            return;
        }

        Log(context, reply.Result, progress.Size, Stopwatch.GetElapsedTime(start));
        if (reply == Reply.ClientClosed) { return; }
        if (reply.Error is { } error) { await error.WriteAsync(context, reply.Details ?? []); return; }
        context.Response.StatusCode = reply.Status;
        await context.Response.WriteAsJsonAsync(reply.Body);
    }

    // Sin conexión, sin respuesta a tiempo o apagándose. Un error de otro tipo es un defecto y da 500.
    // El plazo puede agotarse antes en PostgreSQL que aquí: entonces cancela la orden, y Npgsql no lo cuenta como pasajero.
    private static bool IsDatabaseDown(Exception failure) => failure is PostgresException error
        ? error.IsTransient || error.SqlState == PostgresErrorCodes.QueryCanceled
        : failure is NpgsqlException or TimeoutException;

    // Solo application/json, en UTF-8 y sin comprimir. Que los bytes sean UTF-8 de verdad se comprueba al leerlos.
    public static bool IsPlainJson(HttpRequest request) =>
        StringValues.IsNullOrEmpty(request.Headers.ContentEncoding)
        && MediaTypeHeaderValue.TryParse(request.ContentType, out var type)
        && type.MediaType.Equals("application/json", StringComparison.OrdinalIgnoreCase)
        && (!type.Charset.HasValue || HeaderUtilities.RemoveQuotes(type.Charset).Equals("utf-8", StringComparison.OrdinalIgnoreCase));

    // El secreto de "Authorization: Bearer ...", o vacío si falta, está repetido o es de otro tipo.
    public static string BearerSecret(HttpRequest request)
    {
        const string scheme = "Bearer ";
        return request.Headers.Authorization is [{ } value] && value.StartsWith(scheme, StringComparison.OrdinalIgnoreCase) ? value[scheme.Length..] : "";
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

    // Lo único que se registra de una petición: ni el equipo, ni la credencial, ni nada del contenido.
    public static void Log(HttpContext context, string result, int size, TimeSpan duration) => Logger(context).LogInformation(
        "{Operation}: resultado {Result}, {Size} bytes, {Duration} ms", AgentOperation.Of(context).Label, result, size, (long)duration.TotalMilliseconds);

    // De un fallo se añaden el tipo de excepción y el primer método de KERASS implicado: son nombres del código.
    // El mensaje no se registra nunca, porque podría citar lo recibido.
    private static void LogFailure(HttpContext context, Exception failure, int size, TimeSpan duration)
    {
        var methods = new StackTrace(failure).GetFrames().Select(frame => frame.GetMethod()).Where(method => method is not null).ToList();
        var method = methods.Find(method => method!.DeclaringType?.Namespace?.StartsWith("Kerass", StringComparison.Ordinal) == true)
            ?? methods.FirstOrDefault();
        Logger(context).LogError("{Operation}: resultado {Result}, {Size} bytes, {Duration} ms, causa {Type} en {Class}.{Method}",
            AgentOperation.Of(context).Label, HttpError.Unexpected.Code, size, (long)duration.TotalMilliseconds,
            failure.GetType().Name, method?.DeclaringType?.FullName, method?.Name);
    }

    private static ILogger Logger(HttpContext context) =>
        context.RequestServices.GetRequiredService<ILoggerFactory>().CreateLogger(AgentOperation.Of(context).Category);
}
