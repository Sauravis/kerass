namespace Kerass.Core;

public enum ErrorKind
{
    TooLarge,
    Json,
    Version,
    Limit,
    Contract,
    Semantic,
    // No se pudo terminar de comprobar. No demuestra que el informe sea incorrecto, pero tampoco se acepta.
    Timeout,
}

// Path indica el lugar del informe: "/checks/0/values". Solo contiene posiciones y nombres del contrato,
// nunca valores ni nombres recibidos: los elige quien envía y podrían ser datos personales.
public sealed record ReportError(ErrorKind Kind, string Code, string Path);

public sealed record ValidationResult(IReadOnlyList<ReportError> Errors)
{
    public bool IsValid => Errors.Count == 0;
}
