using Npgsql;

namespace Kerass.Storage;

// Un encargo reservado. MustSearch: pudo crearse antes, así que hay que buscarlo primero.
public sealed record ClaimedTicket(Guid Id, Guid Lease, string Reference, string Title, string Description, int Attempts, bool MustSearch);

// Cola de tickets de una organización, con la cuenta kerass_api. Ninguna transacción queda abierta mientras se habla con la plataforma.
// La hora la pone quien llama, para que las pruebas no tengan que esperar.
public sealed class TicketQueue(NpgsqlDataSource database, Guid organization, int maxPerHour = 2)
{
    // Un intento completo no puede durar más que esto: quien envía lo hace cumplir.
    public static readonly TimeSpan MaxAttemptTime = TimeSpan.FromSeconds(45);

    // Tras un resultado dudoso, margen para que la plataforma termine lo que tuviera a medias antes de buscar el ticket.
    // El servidor web de LEVIAIR corta a los 60 segundos.
    public static readonly TimeSpan SettleTime = TimeSpan.FromMinutes(2);

    private static readonly TimeSpan MaxDelay = TimeSpan.FromHours(1);

    // Reserva el siguiente, si toca. Solo hay un envío en marcha por organización, aunque haya varias copias de la API.
    public Task<ClaimedTicket?> ClaimAsync(DateTimeOffset now, CancellationToken cancellation) => InTransactionAsync(async run =>
    {
        var status = await LockStatusAsync(run);
        if (status.Paused || status.ResumedAt is not { } resumedAt || status.WaitUntil > now.UtcDateTime) { return null; }

        // Una reserva caducada es un proceso interrumpido: no se sabe si llegó a crear el ticket.
        await run.ExecuteAsync(
            """
            UPDATE tickets SET state = 'pending', uncertain = true, lease_id = NULL, lease_until = NULL, next_attempt_at = $2, last_error = 'interrupted'
            WHERE organization_id = $1 AND state = 'sending' AND lease_until <= $2
            """, organization, now.UtcDateTime);

        // Lo anterior a la última reanudación solo sale si una persona lo ha revisado (D-48).
        // Los dudosos ocupan cupo, porque pueden haberse creado. Uno que ya lo ocupa no se bloquea a sí mismo.
        var found = await run.ReadAsync(
            """
            SELECT t.id, t.reference, t.title, t.description, t.attempts, t.uncertain FROM tickets t
            WHERE t.organization_id = $1 AND t.state = 'pending' AND t.next_attempt_at <= $2
              AND (t.created_at > $5 OR EXISTS (SELECT 1 FROM ticket_releases r WHERE r.ticket_id = t.id))
              AND NOT EXISTS (SELECT 1 FROM tickets s WHERE s.organization_id = $1 AND s.state = 'sending')
              AND (SELECT count(*) FROM tickets o WHERE o.organization_id = $1 AND o.id <> t.id
                   AND ((o.state = 'sent' AND o.sent_at > $3) OR (o.state = 'pending' AND o.uncertain))) < $4
            ORDER BY t.next_attempt_at, t.created_at, t.id LIMIT 1
            """,
            row => new ClaimedTicket(row.GetGuid(0), Guid.NewGuid(), row.GetString(1), row.GetString(2), row.GetString(3), row.GetInt32(4) + 1,
                row.GetBoolean(5) || row.GetInt32(4) > 0), organization, now.UtcDateTime, now.UtcDateTime.AddHours(-1), maxPerHour, resumedAt);
        if (found is not [var ticket]) { return null; }

        // "attempts" evita que un informe cancele el encargo que se está reservando ahora.
        var claimed = await run.ExecuteAsync(
            "UPDATE tickets SET state = 'sending', attempts = attempts + 1, lease_id = $2, lease_until = $3 WHERE id = $1 AND state = 'pending'",
            ticket.Id, ticket.Lease, (now + MaxAttemptTime + SettleTime).UtcDateTime);
        return claimed == 1 ? ticket : null;
    }, cancellation);

    // Los cuatro finales de un intento. Devuelven false si la reserva ya no es nuestra: entonces no se cambia nada.

    public Task<bool> SentAsync(ClaimedTicket ticket, string externalId, bool duplicated, DateTimeOffset now, CancellationToken cancellation) =>
        FinishAsync(ticket, "state = 'sent', uncertain = false, last_error = NULL, external_id = $3, duplicated = $4, sent_at = $5", async run =>
            await run.ExecuteAsync("UPDATE itsm_status SET failures = 0, wait_until = NULL, last_success_at = $2 WHERE organization_id = $1", organization, now.UtcDateTime),
            cancellation, externalId, duplicated, now.UtcDateTime);

    // No se arreglará repitiéndolo: espera a una persona.
    public Task<bool> FailedAsync(ClaimedTicket ticket, string error, CancellationToken cancellation) =>
        FinishAsync(ticket, "state = 'failed', last_error = $3", _ => Task.CompletedTask, cancellation, error);

    // Un problema de este encargo. "uncertain" nunca vuelve a false: solo encontrar o crear el ticket lo aclara.
    public Task<bool> RetryLaterAsync(ClaimedTicket ticket, string error, bool uncertain, DateTimeOffset now, CancellationToken cancellation)
    {
        var delay = Delay(ticket.Attempts);
        var next = now + (uncertain && delay < SettleTime ? SettleTime : delay);
        return FinishAsync(ticket, "state = 'pending', last_error = $3, uncertain = uncertain OR $4, next_attempt_at = $5", _ => Task.CompletedTask,
            cancellation, error, uncertain, next.UtcDateTime);
    }

    // Un problema de la plataforma: no se envía nada a nadie hasta que pase la espera. Seguro que no se ha creado nada.
    public Task<bool> WaitAllAsync(ClaimedTicket ticket, string error, TimeSpan? retryAfter, DateTimeOffset now, CancellationToken cancellation) =>
        FinishAsync(ticket, "state = 'pending', last_error = $3, next_attempt_at = $4", async run =>
        {
            var status = await LockStatusAsync(run);
            var delay = retryAfter is not { } asked ? Delay(status.Failures + 1) : asked > MaxDelay ? MaxDelay : asked < TimeSpan.FromSeconds(1) ? TimeSpan.FromSeconds(1) : asked;
            await run.ExecuteAsync("UPDATE itsm_status SET failures = failures + 1, wait_until = $2 WHERE organization_id = $1", organization, (now + delay).UtcDateTime);
        }, cancellation, error, now.UtcDateTime);

    // Insistir empeoraría las cosas, por ejemplo bloqueando la cuenta. Se detiene todo hasta que lo reanude una persona.
    public Task<bool> PauseAsync(ClaimedTicket ticket, string error, DateTimeOffset now, CancellationToken cancellation) =>
        FinishAsync(ticket, "state = 'pending', last_error = $3, next_attempt_at = $4", async run =>
            await run.ExecuteAsync("UPDATE itsm_status SET paused_at = $2, pause_reason = $3 WHERE organization_id = $1 AND paused_at IS NULL", organization, now.UtcDateTime, error),
            cancellation, error, now.UtcDateTime);

    // Al arrancar el servicio, antes de cualquier envío. Si ya estaba en pausa, conserva el motivo.
    public Task PauseOnStartAsync(DateTimeOffset now, CancellationToken cancellation) => InTransactionAsync(async run =>
    {
        await LockStatusAsync(run);
        return await run.ExecuteAsync("UPDATE itsm_status SET paused_at = $2, pause_reason = 'started' WHERE organization_id = $1 AND paused_at IS NULL", organization, now.UtcDateTime);
    }, cancellation);

    // 1, 2, 4... minutos, hasta una hora.
    internal static TimeSpan Delay(int attempts) => TimeSpan.FromMinutes(Math.Min(MaxDelay.TotalMinutes, Math.Pow(2, Math.Clamp(attempts, 1, 10) - 1)));

    private Task<bool> FinishAsync(ClaimedTicket ticket, string changes, Func<Commands, Task> also, CancellationToken cancellation, params object?[] values) =>
        InTransactionAsync(async run =>
        {
            // El mismo orden que al reservar: primero el estado de la organización.
            await LockStatusAsync(run);
            if (await run.ExecuteAsync($"UPDATE tickets SET lease_id = NULL, lease_until = NULL, {changes} WHERE id = $1 AND lease_id = $2", [ticket.Id, ticket.Lease, .. values]) == 0) { return false; }
            await also(run);
            return true;
        }, cancellation);

    private async Task<(bool Paused, DateTime? WaitUntil, int Failures, DateTime? ResumedAt)> LockStatusAsync(Commands run)
    {
        await run.ExecuteAsync("INSERT INTO itsm_status (organization_id) VALUES ($1) ON CONFLICT DO NOTHING", organization);
        return (await run.ReadAsync("SELECT paused_at IS NOT NULL, wait_until, failures, resumed_at FROM itsm_status WHERE organization_id = $1 FOR UPDATE",
            row => (row.GetBoolean(0), row.IsDBNull(1) ? (DateTime?)null : row.GetDateTime(1), row.GetInt32(2), row.IsDBNull(3) ? (DateTime?)null : row.GetDateTime(3)), organization)).Single();
    }

    private async Task<T> InTransactionAsync<T>(Func<Commands, Task<T>> work, CancellationToken cancellation)
    {
        await using var connection = await database.OpenConnectionAsync(cancellation);
        await using var transaction = await connection.BeginTransactionAsync(cancellation);
        var run = new Commands(connection, cancellation);
        // Sin equipo: actúa en nombre de la organización.
        await run.ActAsAsync(organization, null);
        var result = await work(run);
        await transaction.CommitAsync(cancellation);
        return result;
    }
}
