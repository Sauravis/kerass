namespace Kerass.Itsm;

public enum TicketOutcome
{
    Done,
    // Seguro que no se ha creado nada, y a otro ticket le pasaría lo mismo: sin conexión o demasiadas peticiones.
    Unavailable,
    // Se envió y no se sabe si llegó a crearse.
    Uncertain,
    // La plataforma no lo admite. Repetirlo daría lo mismo.
    Rejected,
    // No admite la cuenta. Insistir podría bloquearla.
    LoginRejected,
}

// Code es propio y fijo: nunca contiene texto de la plataforma.
public sealed record TicketAnswer(TicketOutcome Outcome, string Code, IReadOnlyList<string> TicketIds, TimeSpan? RetryAfter = null)
{
    public static TicketAnswer Done(params IReadOnlyList<string> ids) => new(TicketOutcome.Done, "done", ids);
    public static TicketAnswer Fail(TicketOutcome outcome, string code, TimeSpan? retryAfter = null) => new(outcome, code, [], retryAfter);
}

// Lo que KERASS necesita de cualquier plataforma de tickets. No lanza excepciones por fallos de red: los traduce.
public interface ITicketPlatform
{
    // Los tickets que llevan la referencia, del más antiguo al más reciente.
    Task<TicketAnswer> FindAsync(string reference, CancellationToken cancellation);

    // Comprueba la conexión, la cuenta y la categoría sin crear nada.
    Task<TicketAnswer> CheckAsync(CancellationToken cancellation);

    Task<TicketAnswer> CreateAsync(string title, string description, CancellationToken cancellation);
}
