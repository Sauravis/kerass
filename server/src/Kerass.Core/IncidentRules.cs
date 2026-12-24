using System.Text.Json;

namespace Kerass.Core;

public enum Severity { Warning, Critical }

// Qué falla y dónde. Dentro de un equipo, identifica una única incidencia abierta.
public sealed record Problem(string Rule, string Target);

public sealed record OpenIncident(Guid Id, Problem Problem, int HealthyReports);

public enum IncidentStep
{
    // Problema nuevo.
    Open,
    // El informe lo vuelve a señalar.
    Seen,
    // El informe demuestra que está bien, pero falta otro seguido para cerrar.
    Healthy,
    // Segundo informe correcto seguido.
    Resolve,
    // No se ha podido comprobar: sigue abierta y se pierde la cuenta de informes correctos.
    Unknown,
}

// Incident es null al abrir. Severity solo tiene valor en Open y Seen.
public sealed record IncidentChange(IncidentStep Step, Problem Problem, OpenIncident? Incident, Severity? Severity);

// Decide qué pasa con las incidencias de un equipo al recibir un informe. Sin base de datos ni red.
// Solo recibe informes que ya cumplen el contrato.
public static class IncidentRules
{
    public const int HealthyReportsToResolve = 2;

    public static IReadOnlyList<IncidentChange> Evaluate(JsonElement report, IReadOnlyCollection<OpenIncident> open)
    {
        var findings = new Dictionary<Problem, Severity>();
        foreach (var finding in report.GetProperty("findings").EnumerateArray())
        {
            var problem = new Problem(finding.GetProperty("rule").GetString()!, finding.GetProperty("target").GetString()!);
            var severity = finding.GetProperty("severity").GetString() == "critical" ? Severity.Critical : Severity.Warning;
            // Si se repite, cuenta el más grave.
            if (!findings.TryGetValue(problem, out var known) || severity > known) { findings[problem] = severity; }
        }

        var evidence = new Evidence(report, findings.Keys);
        var changes = new List<IncidentChange>();
        foreach (var incident in open)
        {
            changes.Add(findings.Remove(incident.Problem, out var severity) ? new(IncidentStep.Seen, incident.Problem, incident, severity)
                : !evidence.IsHealthy(incident.Problem) ? new(IncidentStep.Unknown, incident.Problem, incident, null)
                : new(incident.HealthyReports + 1 >= HealthyReportsToResolve ? IncidentStep.Resolve : IncidentStep.Healthy, incident.Problem, incident, null));
        }
        changes.AddRange(findings.Select(finding => new IncidentChange(IncidentStep.Open, finding.Key, null, finding.Value)));
        return changes;
    }

    // Que un hallazgo no aparezca no basta: el agente tampoco lo señala cuando no puede medir,
    // o cuando otra avería lo explica. Aquí se busca la prueba de que está bien.
    private sealed class Evidence(JsonElement report, IEnumerable<Problem> findings)
    {
        private readonly List<JsonElement> checks = [.. report.GetProperty("checks").EnumerateArray()];
        private readonly HashSet<Problem> found = [.. findings];

        public bool IsHealthy(Problem problem) => problem.Rule switch
        {
            "disk.low_space" => Measured("disk.free_space", problem.Target) is not null,
            // Windows puede contestar que no lo sabe.
            "disk.unhealthy" => Text(Measured("disk.health", problem.Target), "health") == "healthy",
            "memory.low_available" => Measured("memory.usage", problem.Target) is not null,
            "service.stopped" => Measured("service.state", problem.Target) is { } service && Text(service, "start_mode") != "unknown",
            "network.disconnected" => Measured("network.adapter", problem.Target) is { } adapter && IsTrue(adapter, "connected") && IsTrue(adapter, "valid_address"),
            "network.no_internet" => Online,
            "network.gateway_unreachable" => Online || (!Has("network.disconnected") && IsTrue(Measured("network.gateway", problem.Target), "reachable")),
            "dns.internal_failed" or "dns.resolution_failed" => DnsWorks,
            // El agente solo evalúa los nombres externos si espera Internet. Lo demuestra que señale los que fallan.
            "dns.external_failed" => DnsWorks && Names.All(name => IsTrue(name, "resolved") || Has("dns.name_failed", Target(name))),
            "dns.name_failed" => IsTrue(Measured("dns.resolve", problem.Target), "resolved"),
            // Una regla futura no se cierra hasta saber cómo se comprueba.
            _ => false,
        };

        private bool Online => !Has("network.disconnected") && Text(Measured("network.connectivity", "windows"), "level") == "internet";

        // Sin saber cuáles son internos, se exige medir todos los nombres y que alguno responda.
        private bool DnsWorks => !Has("network.disconnected") && !Has("dns.internal_failed") && !Has("dns.resolution_failed")
            && Names.All(IsOk) && Names.Any(name => IsTrue(name, "resolved"));

        private IEnumerable<JsonElement> Names => checks.Where(check => Id(check) == "dns.resolve");

        // La comprobación, solo si se midió. Si alguna del mismo objeto falló, no se da por medida.
        private JsonElement? Measured(string id, string target)
        {
            var same = checks.Where(check => Id(check) == id && Target(check) == target).ToList();
            return same.Count > 0 && same.All(IsOk) ? same[^1] : null;
        }

        private bool Has(string rule) => found.Any(problem => problem.Rule == rule);
        private bool Has(string rule, string target) => found.Contains(new(rule, target));

        private static string Id(JsonElement check) => check.GetProperty("id").GetString()!;
        private static string Target(JsonElement check) => check.GetProperty("target").GetString()!;
        private static bool IsOk(JsonElement check) => check.GetProperty("status").GetString() == "ok";
        private static bool IsTrue(JsonElement? check, string value) => Value(check, value) is { ValueKind: JsonValueKind.True };
        private static string? Text(JsonElement? check, string value) => Value(check, value)?.GetString();

        private static JsonElement? Value(JsonElement? check, string name) =>
            check is { } item && IsOk(item) && item.GetProperty("values").TryGetProperty(name, out var value) ? value : null;
    }
}

// Los equipos pueden tener mal el reloj, y un informe puede llegar tarde.
public static class ReportClock
{
    private static readonly TimeSpan MaxAhead = TimeSpan.FromMinutes(5);
    private static readonly TimeSpan MaxBehind = TimeSpan.FromHours(25);

    // La hora del informe, o la de recepción si aquella no es creíble.
    public static DateTimeOffset Effective(DateTimeOffset collected, DateTimeOffset received) =>
        collected > received + MaxAhead || collected < received - MaxBehind ? received : collected;
}
