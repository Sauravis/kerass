using Kerass.Core;

namespace Kerass.Api;

// Todos los errores de la ruta de informes, en un solo lugar: código HTTP, código propio y texto.
// Los textos son fijos: nunca incluyen nada recibido.
internal sealed record HttpError(int Status, string Code, string Title)
{
    // Espera que se pide con 429 y 503: un minuto, lo que tarda en renovarse el cupo entero.
    private const string RetryAfterSeconds = "60";

    public static readonly HttpError BodyIncomplete = new(400, "body_incomplete", "El cuerpo de la petición está incompleto o mal formado.");
    public static readonly HttpError JsonInvalid = new(400, "json_invalid", "El contenido no es un JSON correcto.");
    public static readonly HttpError BodyTimeout = new(408, "body_timeout", "El informe ha tardado demasiado en llegar.");
    public static readonly HttpError TooLarge = new(413, "report_too_large", "El informe supera 256 KiB.");
    public static readonly HttpError UnsupportedMediaType = new(415, "unsupported_media_type", "Solo se admite application/json, en UTF-8 y sin comprimir.");
    public static readonly HttpError VersionNotSupported = new(422, "version_not_supported", "La versión del informe no está admitida.");
    public static readonly HttpError TooManyItems = new(422, "too_many_items", "El informe tiene demasiados elementos.");
    public static readonly HttpError ReportInvalid = new(422, "report_invalid", "El informe no cumple el contrato.");
    public static readonly HttpError TooManyRequests = new(429, "too_many_requests", "Demasiadas peticiones.");
    public static readonly HttpError Unexpected = new(500, "internal_error", "Error interno del servicio.");
    public static readonly HttpError ValidationTimeout = new(503, "validation_timeout", "No se ha podido terminar de comprobar el informe.");
    public static readonly HttpError Busy = new(503, "service_busy", "El servicio está ocupado.");

    // Una categoría nueva sin traducción lanza una excepción: una prueba recorre todas.
    public static HttpError For(ErrorKind kind) => kind switch
    {
        ErrorKind.TooLarge => TooLarge,
        ErrorKind.Json => JsonInvalid,
        ErrorKind.Version => VersionNotSupported,
        ErrorKind.Limit => TooManyItems,
        ErrorKind.Contract or ErrorKind.Semantic => ReportInvalid,
        // No demuestra que el informe sea incorrecto: se pide repetirlo, no descartarlo (D-39).
        ErrorKind.Timeout => ValidationTimeout,
        _ => throw new ArgumentOutOfRangeException(nameof(kind)),
    };

    // Problem Details (RFC 9457). Se escribe aquí porque el de ASP.NET Core añade un identificador
    // de seguimiento que puede proceder de una cabecera recibida.
    public async Task WriteAsync(HttpContext context, IReadOnlyList<ReportError> details)
    {
        if (Status is StatusCodes.Status429TooManyRequests or StatusCodes.Status503ServiceUnavailable)
        {
            context.Response.Headers.RetryAfter = RetryAfterSeconds;
        }
        // El resto del cuerpo no se va a leer: la conexión no se puede reutilizar.
        if (Status == StatusCodes.Status408RequestTimeout) { context.Response.Headers.Connection = "close"; }

        context.Response.StatusCode = Status;
        await context.Response.WriteAsJsonAsync(
            new
            {
                title = Title,
                status = Status,
                code = Code,
                errors = details.Select(detail => new { code = detail.Code, path = detail.Path }),
            },
            options: null,
            contentType: "application/problem+json");
    }
}
