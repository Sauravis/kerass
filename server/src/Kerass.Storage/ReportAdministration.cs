using Kerass.Core;
using Npgsql;

namespace Kerass.Storage;

// LastStatus y EffectiveAt son null si el equipo no ha enviado ningún informe. ReceivedAt, también si ese informe ya se ha borrado.
public sealed record DeviceStatusSummary(Guid Id, string Alias, string? LastStatus, DateTime? EffectiveAt, DateTime? ReceivedAt, long OpenIncidents);

// ClockTrusted: si la hora del informe es creíble. Current: si es el que fija el último estado.
public sealed record ReportSummary(Guid Id, string Status, DateTime CollectedAt, DateTime ReceivedAt, bool ClockTrusted, bool Current);

// Consulta de los informes recibidos y del último estado (D-51). Solo lee: ni bloquea filas ni anota auditoría.
public sealed class ReportAdministration(NpgsqlDataSource database) : AdminOperations(database)
{
    // El último estado lo decide IncidentTracker al guardar cada informe. Aquí no se vuelve a calcular.
    public Task<List<DeviceStatusSummary>> ListStatusAsync(Guid organization, CancellationToken cancellation) =>
        ReadOnlyAsync(organization, run => run.ReadAsync(
            """
            SELECT d.id, d.alias, s.overall_status, s.last_effective_at, r.received_at,
                (SELECT count(*) FROM incidents i WHERE i.organization_id = d.organization_id AND i.device_id = d.id AND i.resolved_at IS NULL)
            FROM devices d
            LEFT JOIN device_status s ON s.organization_id = d.organization_id AND s.device_id = d.id
            LEFT JOIN reports r ON r.organization_id = s.organization_id AND r.device_id = s.device_id AND r.report_id = s.last_report_id
            WHERE d.organization_id = $1 ORDER BY d.created_at, d.id
            """,
            row => new DeviceStatusSummary(row.GetGuid(0), row.GetString(1), row.IsDBNull(2) ? null : row.GetString(2),
                row.IsDBNull(3) ? null : row.GetDateTime(3), row.IsDBNull(4) ? null : row.GetDateTime(4), row.GetInt64(5)), organization), cancellation);

    // Los últimos recibidos, que no siempre son los últimos medidos: un informe puede llegar tarde.
    public Task<List<ReportSummary>> ListReportsAsync(Guid organization, Guid device, int limit, CancellationToken cancellation) =>
        ReadOnlyAsync(organization, async run =>
        {
            var found = await run.ReadAsync("SELECT id FROM devices WHERE organization_id = $1 AND id = $2", row => row.GetGuid(0), organization, device);
            if (found.Count == 0) { throw new NotFoundException("No existe ese equipo en esa organización."); }
            return await run.ReadAsync(
                """
                SELECT r.report_id, r.overall_status, r.collected_at, r.received_at, s.last_report_id IS NOT DISTINCT FROM r.report_id
                FROM reports r LEFT JOIN device_status s ON s.organization_id = r.organization_id AND s.device_id = r.device_id
                WHERE r.organization_id = $1 AND r.device_id = $2 ORDER BY r.received_at DESC, r.report_id LIMIT $3
                """,
                row =>
                {
                    var (collected, received) = (row.GetDateTime(2), row.GetDateTime(3));
                    return new ReportSummary(row.GetGuid(0), row.GetString(1), collected, received,
                        ReportClock.Effective(collected, received) == new DateTimeOffset(collected), row.GetBoolean(4));
                }, organization, device, limit);
        }, cancellation);

    // PostgreSQL rechaza cualquier cambio dentro de esta transacción, aunque la cuenta tenga permiso para hacerlo.
    private Task<T> ReadOnlyAsync<T>(Guid organization, Func<Commands, Task<T>> work, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            await run.ExecuteAsync("SET TRANSACTION READ ONLY");
            await RequireOrganizationAsync(run, organization);
            return await work(run);
        }, cancellation);
}
