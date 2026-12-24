namespace Kerass.Core;

// Plazo total para validar un informe. Se consulta a menudo desde el propio trabajo, sin hilos ni tareas aparte:
// cuando se agota, la validación termina ahí y no queda nada en marcha.
internal sealed class Deadline(TimeProvider clock, TimeSpan limit)
{
    private readonly long start = clock.GetTimestamp();

    public void Check() => Remaining();

    // Tiempo que queda, siempre mayor que cero: si no queda, interrumpe la validación.
    public TimeSpan Remaining()
    {
        var remaining = limit - clock.GetElapsedTime(start);
        return remaining > TimeSpan.Zero ? remaining : throw Expired();
    }

    public static ValidationTimeoutException Expired() => new("validation_timeout", "");
}

// Interrumpe la validación completa. Si solo se anotara un error, una condición "if" lo tomaría por
// "no se cumple" y se saltaría su regla. ReportValidator la convierte en un error: nunca sale de Kerass.Core.
internal sealed class ValidationTimeoutException(string code, string path) : Exception
{
    public string Code { get; } = code;
    public string Path { get; } = path;
}
