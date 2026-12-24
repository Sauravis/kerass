using Kerass.Core;
using Kerass.Storage;

namespace Kerass.Api;

// Recibe un informe de un equipo dado de alta y lo guarda. Primero lo barato y lo que descarta a desconocidos:
// sin una credencial válida no se lee el contenido.
internal static class ReportReception
{
    public const string Route = "/api/v1/agent/reports";

    public static void MapReportReception(this IEndpointRouteBuilder app) =>
        app.MapPost(Route, (HttpContext context) => AgentRequest.RunAsync(context, HandleAsync))
            .RequireRateLimiting(AgentServices.ReportPolicy).WithMetadata(AgentOperation.Report);

    private static async Task<Reply> HandleAsync(HttpContext context, AgentRequest.Progress progress)
    {
        var services = context.RequestServices;
        var clientGone = context.RequestAborted;
        if (!AgentRequest.IsPlainJson(context.Request)) { return HttpError.UnsupportedMediaType; }

        if (Secret.HashOfCredential(AgentRequest.BearerSecret(context.Request)) is not { } credential) { return HttpError.Unauthorized; }
        if (await services.GetRequiredService<AuthenticateAgent>()(credential, clientGone) is not { } device) { return HttpError.Unauthorized; }

        using var lease = services.GetRequiredService<DeviceLimiter>().Enter(device);
        if (!lease.IsAcquired) { return HttpError.TooManyRequests; }

        var body = await RequestBody.ReadAsync(context, ReportLimits.MaxBytes, HttpError.TooLarge, services.GetRequiredService<AgentLimits>().BodyTimeout);
        progress.Size = body.Bytes.Length;
        if (body.ClientClosed) { return Reply.ClientClosed; }
        if (body.Error is not null) { return body.Error; }

        var validation = await services.GetRequiredService<ValidationGate>().TryValidateAsync(body.Bytes, clientGone);
        if (validation is null) { return HttpError.Busy; }
        // Kerass.Core se detiene en el primer paso que falla: todos los errores son de la misma categoría.
        if (!validation.IsValid) { return (Reply)HttpError.For(validation.Errors[0].Kind) with { Details = validation.Errors }; }

        // Vuelve a comprobar la credencial: pudo revocarse mientras llegaba el informe.
        // Se responde después de confirmar la transacción: nunca se dice "recibido" sin haberlo guardado.
        return await services.GetRequiredService<SaveReport>()(credential, body.Bytes, validation, clientGone) switch
        {
            SaveResult.Saved => new Reply("accepted", StatusCodes.Status202Accepted, new { status = "accepted" }),
            SaveResult.AlreadySaved => new Reply("duplicate", StatusCodes.Status202Accepted, new { status = "duplicate" }),
            SaveResult.Conflict => HttpError.ReportConflict,
            SaveResult.NotAuthorized => HttpError.Unauthorized,
            SaveResult.OtherInstallation => HttpError.InstallationMismatch,
            var other => throw new InvalidOperationException($"Resultado sin respuesta: {other}."),
        };
    }
}
