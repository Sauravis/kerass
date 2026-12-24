namespace Kerass.Core;

// Límites que fija el servidor. No están en el contrato porque el agente no los garantiza.
public static class ReportLimits
{
    public const int MaxBytes = 256 * 1024;
    public const int MaxChecks = 200;
    public const int MaxFindings = 200;

    // Cada objeto o lista abierto cuenta un nivel, y el informe es el primero. Los valores simples no cuentan.
    // Un informe normal tiene cuatro: informe, checks, comprobación y values.
    public const int MaxDepth = 8;

    // Un informe hostil no debe producir una respuesta enorme.
    public const int MaxErrors = 20;

    // Plazos. Un informe normal tarda milisegundos: solo se agotan si algo va mal.
    // El del informe es el que manda: un patrón nunca recibe más tiempo del que le queda al informe.
    internal static readonly TimeSpan MaxValidationTime = TimeSpan.FromSeconds(2);
    internal static readonly TimeSpan MaxPatternTime = TimeSpan.FromSeconds(1);
}
