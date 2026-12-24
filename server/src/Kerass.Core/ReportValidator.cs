using System.Text.Json;

namespace Kerass.Core;

// Comprueba un informe por pasos, del más barato al más caro. Si uno falla, no se ejecutan los siguientes.
// No guarda estado entre informes: se puede compartir una sola instancia.
public sealed class ReportValidator
{
    private static readonly JsonDocumentOptions JsonOptions = new()
    {
        AllowDuplicateProperties = false,
        MaxDepth = ReportLimits.MaxDepth,
    };

    private readonly ContractSchema schema;
    private readonly TimeSpan maxTime;
    private readonly TimeProvider clock;

    public ReportValidator() : this(ContractSchema.Load(), ReportLimits.MaxValidationTime, TimeProvider.System) { }

    // Para las pruebas: permite usar otro esquema, otro plazo y un reloj simulado.
    internal ReportValidator(ContractSchema schema, TimeSpan maxTime, TimeProvider clock)
    {
        this.schema = schema;
        this.maxTime = maxTime;
        this.clock = clock;
    }

    public ValidationResult Validate(ReadOnlyMemory<byte> json)
    {
        if (json.Length > ReportLimits.MaxBytes) { return Fail(ErrorKind.TooLarge, "report_too_large", ""); }

        var deadline = new Deadline(clock, maxTime);
        try
        {
            var result = Check(json, deadline);
            deadline.Check();
            return result;
        }
        // Lo averiguado hasta ese momento se descarta: el informe no se ha comprobado entero.
        catch (ValidationTimeoutException timeout) { return Fail(ErrorKind.Timeout, timeout.Code, timeout.Path); }
    }

    private ValidationResult Check(ReadOnlyMemory<byte> json, Deadline deadline)
    {
        using var document = Parse(json);
        if (document is null || !HasReadableText(document.RootElement, deadline)) { return Fail(ErrorKind.Json, "json_invalid", ""); }
        var report = document.RootElement;

        if (HasOtherVersion(report)) { return Fail(ErrorKind.Version, "version_not_supported", "/schema_version"); }

        if (HasMoreThan(report, "checks", ReportLimits.MaxChecks)) { return Fail(ErrorKind.Limit, "too_many_items", "/checks"); }
        if (HasMoreThan(report, "findings", ReportLimits.MaxFindings)) { return Fail(ErrorKind.Limit, "too_many_items", "/findings"); }

        var errors = schema.Evaluate(report, ReportLimits.MaxErrors, deadline);
        return new ValidationResult(errors.Count > 0 ? errors : ReportSemantics.Check(report, ReportLimits.MaxErrors, deadline));
    }

    private static ValidationResult Fail(ErrorKind kind, string code, string path) => new([new ReportError(kind, code, path)]);

    // Devuelve null si no es un JSON correcto. La excepción se descarta a propósito: su mensaje puede citar el informe.
    private static JsonDocument? Parse(ReadOnlyMemory<byte> json)
    {
        try { return JsonDocument.Parse(json, JsonOptions); }
        catch (Exception error) when (error is JsonException or InvalidOperationException) { return null; }
    }

    // .NET no comprueba los textos hasta que se leen. Dos defectos aparecen solo entonces: los bytes que no son
    // UTF-8 y un texto como "\ud800", que es la mitad de un carácter. Se leen todos aquí para detectarlos ahora.
    private static bool HasReadableText(JsonElement report, Deadline deadline)
    {
        try
        {
            ReadAllText(report, deadline);
            return true;
        }
        catch (InvalidOperationException) { return false; }
    }

    private static void ReadAllText(JsonElement element, Deadline deadline)
    {
        deadline.Check();
        switch (element.ValueKind)
        {
            case JsonValueKind.Object:
                foreach (var property in element.EnumerateObject())
                {
                    _ = property.Name;
                    ReadAllText(property.Value, deadline);
                }
                break;
            case JsonValueKind.Array:
                foreach (var item in element.EnumerateArray()) { ReadAllText(item, deadline); }
                break;
            case JsonValueKind.String:
                _ = element.GetString();
                break;
        }
    }

    // Si falta la versión, o el informe ni siquiera es un objeto, lo indicará el esquema.
    private bool HasOtherVersion(JsonElement report) =>
        report.ValueKind == JsonValueKind.Object
        && report.TryGetProperty("schema_version", out var version)
        && !(version.ValueKind == JsonValueKind.String && version.ValueEquals(schema.Version));

    private static bool HasMoreThan(JsonElement report, string list, int limit) =>
        report.ValueKind == JsonValueKind.Object
        && report.TryGetProperty(list, out var items)
        && items.ValueKind == JsonValueKind.Array
        && items.GetArrayLength() > limit;
}
