using System.Text.Json;
using System.Text.RegularExpressions;
using Kerass.Storage;

namespace Kerass.Api;

// Cambia un código de alta por la credencial del equipo (D-43). El código viaja en la cabecera, como la credencial.
internal static partial class Enrollment
{
    public const string Route = "/api/v1/agent/enroll";
    public const int MaxBytes = 1024;

    private static readonly JsonDocumentOptions JsonOptions = new() { AllowDuplicateProperties = false, MaxDepth = 2 };

    public static void MapEnrollment(this IEndpointRouteBuilder app) =>
        app.MapPost(Route, (HttpContext context) => AgentRequest.RunAsync(context, HandleAsync))
            .RequireRateLimiting(AgentServices.EnrollmentPolicy).WithMetadata(AgentOperation.Enrollment);

    private static async Task<Reply> HandleAsync(HttpContext context, AgentRequest.Progress progress)
    {
        var services = context.RequestServices;
        if (!AgentRequest.IsPlainJson(context.Request)) { return HttpError.UnsupportedMediaType; }
        if (Secret.HashOfCode(AgentRequest.BearerSecret(context.Request)) is not { } code) { return HttpError.Unauthorized; }

        var body = await RequestBody.ReadAsync(context, MaxBytes, HttpError.EnrollmentTooLarge, services.GetRequiredService<AgentLimits>().BodyTimeout);
        progress.Size = body.Bytes.Length;
        if (body.ClientClosed) { return Reply.ClientClosed; }
        if (body.Error is not null) { return body.Error; }

        using var json = Parse(body.Bytes);
        if (json is null) { return HttpError.JsonInvalid; }
        if (InstallationIn(json.RootElement) is not { } installation) { return HttpError.EnrollmentInvalid; }

        var credential = Secret.NewAgentCredential();
        switch (await services.GetRequiredService<EnrollAgent>()(code, installation, credential.Hash(), context.RequestAborted))
        {
            case EnrollResult.Rejected: return HttpError.Unauthorized;
            case EnrollResult.InstallationInUse: return HttpError.InstallationInUse;
        }

        // La única vez que se muestra. Si la respuesta se pierde, hace falta otro código para la misma ficha.
        context.Response.Headers.CacheControl = "no-store";
        return new("enrolled", StatusCodes.Status201Created, new { credential = credential.Reveal() });
    }

    // La excepción se descarta a propósito: su mensaje puede citar lo recibido.
    private static JsonDocument? Parse(ReadOnlyMemory<byte> bytes)
    {
        try { return JsonDocument.Parse(bytes, JsonOptions); }
        catch (Exception error) when (error is JsonException or InvalidOperationException) { return null; }
    }

    // Un único campo, con la misma forma que en el contrato del informe. Cualquier otra cosa se rechaza.
    private static Guid? InstallationIn(JsonElement request)
    {
        if (request.ValueKind != JsonValueKind.Object || request.GetPropertyCount() != 1
            || !request.TryGetProperty("installation_id", out var value) || value.ValueKind != JsonValueKind.String) { return null; }
        string text;
        try { text = value.GetString()!; }
        catch (InvalidOperationException) { return null; } // Bytes que no son UTF-8 o medio carácter.
        return Uuid().IsMatch(text) ? Guid.Parse(text) : null;
    }

    [GeneratedRegex(@"\A[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\z", RegexOptions.CultureInvariant)]
    private static partial Regex Uuid();
}
