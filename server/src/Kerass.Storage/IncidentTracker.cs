using System.Globalization;
using System.Security.Cryptography;
using System.Text.Json;
using Kerass.Core;

namespace Kerass.Storage;

// Aplica un informe recién guardado a las incidencias de su equipo, dentro de la misma transacción:
// o quedan guardados el informe, sus incidencias y sus encargos de ticket, o no queda nada (D-46).
internal static class IncidentTracker
{
    // withTickets: hay una plataforma de tickets configurada para esta organización.
    public static async Task ApplyAsync(Commands run, DeviceIdentity device, JsonElement report, bool withTickets)
    {
        var (organization, id) = (device.OrganizationId, device.DeviceId);

        // Primero, la fila del equipo: dos informes simultáneos se ponen en fila. La hora se pide después de esperar.
        await run.ExecuteAsync("INSERT INTO device_status (organization_id, device_id) VALUES ($1, $2) ON CONFLICT DO NOTHING", organization, id);
        await run.ReadAsync("SELECT 1 FROM device_status WHERE organization_id = $1 AND device_id = $2 FOR UPDATE", row => row.GetInt32(0), organization, id);
        var (last, now) = (await run.ReadAsync("SELECT last_effective_at, clock_timestamp() FROM device_status WHERE organization_id = $1 AND device_id = $2",
            row => (row.IsDBNull(0) ? (DateTime?)null : row.GetDateTime(0), row.GetDateTime(1)), organization, id)).Single();

        var collected = DateTime.ParseExact(report.GetProperty("collected_at").GetString()!, "yyyy-MM-dd'T'HH:mm:ss'Z'",
            CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal);
        var seenAt = ReportClock.Effective(collected, now).UtcDateTime;
        // Un informe atrasado completa el historial, pero no dice nada del estado actual.
        if (seenAt < last) { return; }

        var open = await run.ReadAsync("SELECT id, rule, target, healthy_reports FROM incidents WHERE organization_id = $1 AND device_id = $2 AND resolved_at IS NULL",
            row => new OpenIncident(row.GetGuid(0), new(row.GetString(1), row.GetString(2)), row.GetInt32(3)), organization, id);
        foreach (var change in IncidentRules.Evaluate(report, open))
        {
            var incident = change.Incident?.Id ?? Guid.NewGuid();
            await SaveAsync(run, device, change, incident, seenAt);
            if (change.Severity == Severity.Critical && withTickets) { await OrderTicketAsync(run, device, change.Problem, incident, seenAt); }
        }

        await run.ExecuteAsync("UPDATE device_status SET last_report_id = $3, last_effective_at = $4, overall_status = $5 WHERE organization_id = $1 AND device_id = $2",
            organization, id, report.GetProperty("report_id").GetGuid(), seenAt, report.GetProperty("overall_status").GetString());
    }

    private static async Task SaveAsync(Commands run, DeviceIdentity device, IncidentChange change, Guid incident, DateTime seenAt)
    {
        var severity = change.Severity == Severity.Critical ? "critical" : "warning";
        switch (change.Step)
        {
            case IncidentStep.Open:
                await run.ExecuteAsync(
                    "INSERT INTO incidents (id, organization_id, device_id, rule, target, severity, opened_at, last_seen_at) VALUES ($1, $2, $3, $4, $5, $6, $7, $7)",
                    incident, device.OrganizationId, device.DeviceId, change.Problem.Rule, change.Problem.Target, severity, seenAt);
                break;
            case IncidentStep.Seen:
                await run.ExecuteAsync("UPDATE incidents SET severity = $2, last_seen_at = $3, healthy_reports = 0 WHERE id = $1", incident, severity, seenAt);
                break;
            case IncidentStep.Healthy:
                await run.ExecuteAsync("UPDATE incidents SET healthy_reports = $2 WHERE id = $1", incident, change.Incident!.HealthyReports + 1);
                break;
            case IncidentStep.Unknown:
                await run.ExecuteAsync("UPDATE incidents SET healthy_reports = 0 WHERE id = $1 AND healthy_reports > 0", incident);
                break;
            case IncidentStep.Resolve:
                await run.ExecuteAsync("UPDATE incidents SET healthy_reports = $2, resolved_at = $3, resolved_by = 'reports' WHERE id = $1",
                    incident, IncidentRules.HealthyReportsToResolve, seenAt);
                await CancelTicketAsync(run, incident);
                break;
            default: throw new InvalidOperationException("Paso de incidencia sin tratar.");
        }
    }

    // Resuelto antes del primer intento: ya no hace falta el ticket. Si el envío ha empezado, sigue su curso.
    internal static Task<int> CancelTicketAsync(Commands run, Guid incident) =>
        run.ExecuteAsync("UPDATE tickets SET state = 'cancelled' WHERE incident_id = $1 AND state = 'pending' AND attempts = 0", incident);

    private static async Task OrderTicketAsync(Commands run, DeviceIdentity device, Problem problem, Guid incident, DateTime seenAt)
    {
        var ordered = await run.ReadAsync("SELECT 1 FROM tickets WHERE incident_id = $1", row => row.GetInt32(0), incident);
        if (ordered.Count > 0) { return; }

        var alias = (await run.ReadAsync("SELECT alias FROM devices WHERE organization_id = $1 AND id = $2",
            row => row.GetString(0), device.OrganizationId, device.DeviceId)).Single();
        // 60 bits al azar, sin letras que se confundan con números. No dice nada del equipo.
        var ticket = TicketText.For("KERASS-" + RandomNumberGenerator.GetString("0123456789ABCDEFGHJKMNPQRSTVWXYZ", 12), problem, alias, seenAt);
        await run.ExecuteAsync("INSERT INTO tickets (organization_id, device_id, incident_id, reference, title, description) VALUES ($1, $2, $3, $4, $5, $6)",
            device.OrganizationId, device.DeviceId, incident, ticket.Reference, ticket.Title, ticket.Description);
    }
}
