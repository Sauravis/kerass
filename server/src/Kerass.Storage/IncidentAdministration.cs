using Npgsql;

namespace Kerass.Storage;

// ResolvedBy es null si sigue abierta.
public sealed record IncidentSummary(Guid Id, string Alias, string Rule, string Target, string Severity, DateTime OpenedAt, DateTime LastSeenAt, string? ResolvedBy);

public sealed record TicketSummary(Guid Id, string Alias, string Reference, string State, int Attempts, DateTime CreatedAt, DateTime? NextAttemptAt, string? LastError, string? ExternalId, bool Duplicated, bool Held);

public sealed record TicketContent(string Reference, string Title, string Description);

// Held: pendientes que no saldrán sin revisarlos. PausedAt es null también si nunca se ha configurado: entonces Paused es true.
public sealed record QueueSummary(bool Paused, long Held, long Pending, long Sending, long Sent, long Failed, long Cancelled, DateTime? OldestPendingAt,
    int Failures, DateTime? WaitUntil, DateTime? PausedAt, string? PauseReason, DateTime? LastSuccessAt);

// Consulta de incidencias y de la cola de tickets, y las pocas operaciones que puede hacer una persona (D-46).
public sealed class IncidentAdministration(NpgsqlDataSource database) : AdminOperations(database)
{
    // Pendiente y sin revisar, con el envío en pausa o creado antes de reanudarlo. La misma regla que aplica TicketQueue.
    private const string Held =
        "(t.state = 'pending' AND (s.paused_at IS NOT NULL OR s.resumed_at IS NULL OR t.created_at <= s.resumed_at) AND NOT EXISTS (SELECT 1 FROM ticket_releases r WHERE r.ticket_id = t.id))";

    private const string ReleaseSql = "INSERT INTO ticket_releases (organization_id, ticket_id) VALUES ($1, $2) ON CONFLICT DO NOTHING";

    // Primero las abiertas y, dentro de cada grupo, las más recientes.
    public Task<List<IncidentSummary>> ListIncidentsAsync(Guid organization, int limit, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            await RequireOrganizationAsync(run, organization);
            return await run.ReadAsync(
                """
                SELECT i.id, d.alias, i.rule, i.target, i.severity, i.opened_at, i.last_seen_at, i.resolved_by
                FROM incidents i JOIN devices d ON d.organization_id = i.organization_id AND d.id = i.device_id
                WHERE i.organization_id = $1 ORDER BY (i.resolved_at IS NULL) DESC, i.opened_at DESC, i.id LIMIT $2
                """,
                row => new IncidentSummary(row.GetGuid(0), row.GetString(1), row.GetString(2), row.GetString(3), row.GetString(4),
                    row.GetDateTime(5), row.GetDateTime(6), row.IsDBNull(7) ? null : row.GetString(7)), organization, limit);
        }, cancellation);

    // Para lo que ningún informe puede cerrar, como un disco retirado. Devuelve false si ya estaba cerrada.
    public Task<bool> CloseIncidentAsync(Guid organization, Guid incident, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            var device = await DeviceOfAsync(run, "incidents", organization, incident, "No existe esa incidencia en esa organización.");
            await LockDeviceAsync(run, organization, device);
            var closed = await run.ExecuteAsync(
                "UPDATE incidents SET resolved_at = clock_timestamp(), resolved_by = 'admin' WHERE id = $1 AND resolved_at IS NULL", incident);
            if (closed == 0) { return false; }
            await IncidentTracker.CancelTicketAsync(run, incident);
            await AuditAsync(run, organization, device, "incident.closed");
            return true;
        }, cancellation);

    public Task<List<TicketSummary>> ListTicketsAsync(Guid organization, int limit, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            await RequireOrganizationAsync(run, organization);
            return await run.ReadAsync(
                $"""
                SELECT t.id, d.alias, t.reference, t.state, t.attempts, t.created_at,
                    CASE WHEN t.state = 'pending' THEN t.next_attempt_at END, t.last_error, t.external_id, t.duplicated, {Held}
                FROM tickets t JOIN devices d ON d.organization_id = t.organization_id AND d.id = t.device_id
                LEFT JOIN itsm_status s ON s.organization_id = t.organization_id
                WHERE t.organization_id = $1 ORDER BY t.created_at DESC, t.id LIMIT $2
                """,
                row => new TicketSummary(row.GetGuid(0), row.GetString(1), row.GetString(2), row.GetString(3), row.GetInt32(4), row.GetDateTime(5),
                    row.IsDBNull(6) ? null : row.GetDateTime(6), row.IsDBNull(7) ? null : row.GetString(7), row.IsDBNull(8) ? null : row.GetString(8), row.GetBoolean(9), row.GetBoolean(10)),
                organization, limit);
        }, cancellation);

    // Solo un envío fallido. Antes de crear el ticket se buscará por su referencia. Devuelve false si no había fallado.
    public Task<bool> RetryTicketAsync(Guid organization, Guid ticket, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            var device = await DeviceOfAsync(run, "tickets", organization, ticket, "No existe ese ticket en esa organización.");
            await LockDeviceAsync(run, organization, device);
            var retried = await run.ExecuteAsync(
                "UPDATE tickets SET state = 'pending', uncertain = true, next_attempt_at = clock_timestamp(), last_error = NULL WHERE id = $1 AND state = 'failed'", ticket);
            if (retried > 0)
            {
                // Quien lo repite ya lo ha revisado.
                await run.ExecuteAsync(ReleaseSql, organization, ticket);
                await AuditAsync(run, organization, device, "ticket.retried");
            }
            return retried > 0;
        }, cancellation);

    public Task<QueueSummary> ReadQueueAsync(Guid organization, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            await RequireOrganizationAsync(run, organization);
            return (await run.ReadAsync(
                $"""
                SELECT t.*, coalesce(s.failures, 0), s.wait_until, s.paused_at, s.pause_reason, s.last_success_at, s.paused_at IS NOT NULL OR s.resumed_at IS NULL,
                    (SELECT count(*) FROM tickets t WHERE t.organization_id = $1 AND {Held})
                FROM (SELECT count(*) FILTER (WHERE state = 'pending'), count(*) FILTER (WHERE state = 'sending'), count(*) FILTER (WHERE state = 'sent'),
                             count(*) FILTER (WHERE state = 'failed'), count(*) FILTER (WHERE state = 'cancelled'), min(created_at) FILTER (WHERE state = 'pending')
                      FROM tickets WHERE organization_id = $1) t
                LEFT JOIN itsm_status s ON s.organization_id = $1
                """,
                row => new QueueSummary(row.GetBoolean(11), row.GetInt64(12), row.GetInt64(0), row.GetInt64(1), row.GetInt64(2), row.GetInt64(3), row.GetInt64(4), Time(row, 5),
                    row.GetInt32(6), Time(row, 7), Time(row, 8), row.IsDBNull(9) ? null : row.GetString(9), Time(row, 10)), organization)).Single();
        }, cancellation);

    // Lo que se enviaría, para revisarlo antes.
    public Task<TicketContent> ReadTicketAsync(Guid organization, Guid ticket, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            var found = await run.ReadAsync("SELECT reference, title, description FROM tickets WHERE organization_id = $1 AND id = $2",
                row => new TicketContent(row.GetString(0), row.GetString(1), row.GetString(2)), organization, ticket);
            return found.Count == 1 ? found[0] : throw new NotFoundException("No existe ese ticket en esa organización.");
        }, cancellation);

    // Autoriza el envío de un encargo retenido. Devuelve false si no está pendiente o ya se había autorizado.
    public Task<bool> ReleaseTicketAsync(Guid organization, Guid ticket, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            var device = await DeviceOfAsync(run, "tickets", organization, ticket, "No existe ese ticket en esa organización.");
            await LockDeviceAsync(run, organization, device);
            var pending = await run.ReadAsync("SELECT 1 FROM tickets WHERE id = $1 AND state = 'pending'", row => row.GetInt32(0), ticket);
            if (pending.Count == 0 || await run.ExecuteAsync(ReleaseSql, organization, ticket) == 0) { return false; }
            await AuditAsync(run, organization, device, "ticket.released");
            return true;
        }, cancellation);

    // Detiene el envío. Lo que ya esté en marcha termina. Devuelve false si ya estaba en pausa.
    public Task<bool> PauseAsync(Guid organization, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            await RequireStatusAsync(run, organization);
            var paused = await run.ExecuteAsync(
                "UPDATE itsm_status SET paused_at = clock_timestamp(), pause_reason = 'manual' WHERE organization_id = $1 AND paused_at IS NULL", organization);
            if (paused > 0) { await AuditAsync(run, organization, null, "itsm.paused"); }
            return paused > 0;
        }, cancellation);

    // Quita la pausa y la espera común. Lo que ya estaba en la cola queda retenido hasta revisarlo. Devuelve false si no estaba en pausa.
    public Task<bool> ResumeAsync(Guid organization, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            await RequireStatusAsync(run, organization);
            var resumed = await run.ExecuteAsync(
                "UPDATE itsm_status SET resumed_at = clock_timestamp(), paused_at = NULL, pause_reason = NULL, wait_until = NULL, failures = 0 WHERE organization_id = $1 AND paused_at IS NOT NULL", organization);
            if (resumed > 0) { await AuditAsync(run, organization, null, "itsm.resumed"); }
            return resumed > 0;
        }, cancellation);

    // La fila nace en pausa.
    private static async Task RequireStatusAsync(Commands run, Guid organization)
    {
        await RequireOrganizationAsync(run, organization);
        await run.ExecuteAsync("INSERT INTO itsm_status (organization_id) VALUES ($1) ON CONFLICT DO NOTHING", organization);
    }

    private static async Task<Guid> DeviceOfAsync(Commands run, string table, Guid organization, Guid id, string missing)
    {
        var found = await run.ReadAsync($"SELECT device_id FROM {table} WHERE organization_id = $1 AND id = $2", row => row.GetGuid(0), organization, id);
        return found.Count == 1 ? found[0] : throw new NotFoundException(missing);
    }

    private static DateTime? Time(NpgsqlDataReader row, int column) => row.IsDBNull(column) ? null : row.GetDateTime(column);
}
