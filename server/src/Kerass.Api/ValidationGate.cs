using Kerass.Core;

namespace Kerass.Api;

// Validar usa CPU. Se limita cuántos informes se validan a la vez, para que muchos juntos no se retrasen
// unos a otros hasta agotar su plazo.
internal sealed class ValidationGate(ValidateReport validate, ReceptionLimits limits)
{
    private readonly SemaphoreSlim slots = new(limits.ParallelValidations);

    // Devuelve null si no queda un hueco a tiempo. La espera es limitada y termina si el cliente se va.
    public async Task<ValidationResult?> TryValidateAsync(ReadOnlyMemory<byte> json, CancellationToken clientGone)
    {
        if (!await slots.WaitAsync(limits.ValidationWait, clientGone)) { return null; }
        try { return validate(json); }
        finally { slots.Release(); }
    }
}
