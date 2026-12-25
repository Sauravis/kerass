using Npgsql;

namespace Kerass.Storage;

// Emptied: informes que han perdido el contenido. Deleted: filas de informes borradas. Audit: entradas de auditoría borradas.
public sealed record CleaningResult(long Emptied, long Deleted, long Audit);

// Reports y WithContent cuentan todos los informes. Los otros tres, lo que borraría ahora una limpieza.
public sealed record RetentionSummary(long Reports, long WithContent, long ToEmpty, long ToDelete, long AuditToDelete);

// Borra lo que supera su plazo (D-54). Los plazos y el último informe de cada equipo los protege la base con sus políticas:
// aquí no se repiten esas reglas, solo se busca lo vencido.
// Va por tandas, y cada una se confirma entera. Si se interrumpe, lo hecho es válido y repetir sigue por donde iba.
public sealed class DataRetention(NpgsqlDataSource database, int batch = 1000) : AdminOperations(database)
{
    // Por equipo, para usar el índice. SKIP LOCKED: dos limpiezas a la vez no se esperan ni se bloquean entre sí.
    // FOR UPDATE aplica además la política de vaciar, así que el último informe nunca entra en una tanda.
    private const string Empty =
        """
        WITH expired AS (
            SELECT report_id FROM reports
            WHERE organization_id = $1 AND device_id = $2 AND received_at < now() - report_content_kept() AND body IS NOT NULL
            LIMIT $3 FOR UPDATE SKIP LOCKED)
        UPDATE reports SET body = NULL FROM expired WHERE organization_id = $1 AND device_id = $2 AND reports.report_id = expired.report_id
        """;

    private const string Delete =
        """
        WITH expired AS (
            SELECT report_id FROM reports
            WHERE organization_id = $1 AND device_id = $2 AND received_at < now() - report_kept()
            LIMIT $3 FOR UPDATE SKIP LOCKED)
        DELETE FROM reports USING expired WHERE organization_id = $1 AND device_id = $2 AND reports.report_id = expired.report_id
        """;

    // La auditoría no se puede bloquear ni modificar, solo borrar.
    private const string DeleteAudit =
        "DELETE FROM audit_log WHERE id IN (SELECT id FROM audit_log WHERE organization_id = $1 AND occurred_at < now() - audit_kept() ORDER BY id LIMIT $2)";

    public async Task<CleaningResult> CleanAsync(Guid organization, CancellationToken cancellation)
    {
        var devices = await InTransactionAsync(organization, async run =>
        {
            await RequireOrganizationAsync(run, organization);
            return await run.ReadAsync("SELECT id FROM devices WHERE organization_id = $1 ORDER BY id", row => row.GetGuid(0), organization);
        }, cancellation);

        var audited = false;
        var (emptied, deleted) = (0L, 0L);
        foreach (var device in devices)
        {
            // Primero borrar: así no se vacía lo que va a desaparecer.
            deleted += await RepeatAsync(run => run.ExecuteAsync(Delete, organization, device, batch));
            emptied += await RepeatAsync(run => run.ExecuteAsync(Empty, organization, device, batch));
        }
        return new(emptied, deleted, await RepeatAsync(run => run.ExecuteAsync(DeleteAudit, organization, batch)));

        // La primera tanda que cambia algo lleva la entrada de auditoría en su misma transacción. Una sola por limpieza.
        async Task<long> RepeatAsync(Func<Commands, Task<int>> work)
        {
            for (var total = 0L; ;)
            {
                var changed = await InTransactionAsync(organization, async run =>
                {
                    var rows = await work(run);
                    if (rows > 0 && !audited) { await AuditAsync(run, organization, null, "data.cleaned"); }
                    return rows;
                }, cancellation);
                if (changed == 0) { return total; }
                audited = true;
                total += changed;
            }
        }
    }

    // Lo que haría una limpieza, sin cambiar nada.
    public Task<RetentionSummary> SummarizeAsync(Guid organization, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            await run.ExecuteAsync("SET TRANSACTION READ ONLY");
            await RequireOrganizationAsync(run, organization);
            return (await run.ReadAsync(
                """
                SELECT count(*), count(r.body),
                    count(r.body) FILTER (WHERE other AND r.received_at < now() - report_content_kept() AND r.received_at >= now() - report_kept()),
                    count(*) FILTER (WHERE other AND r.received_at < now() - report_kept()),
                    (SELECT count(*) FROM audit_log WHERE organization_id = $1 AND occurred_at < now() - audit_kept())
                FROM reports r
                LEFT JOIN device_status s ON s.organization_id = r.organization_id AND s.device_id = r.device_id
                CROSS JOIN LATERAL (SELECT s.last_report_id <> r.report_id AS other) AS last
                WHERE r.organization_id = $1
                """,
                row => new RetentionSummary(row.GetInt64(0), row.GetInt64(1), row.GetInt64(2), row.GetInt64(3), row.GetInt64(4)), organization)).Single();
        }, cancellation);
}
