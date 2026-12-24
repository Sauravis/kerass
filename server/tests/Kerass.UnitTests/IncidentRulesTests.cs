using System.Text.Json;
using System.Text.Json.Nodes;
using Kerass.Core;
using Xunit;

namespace Kerass.UnitTests;

// Qué abre, mantiene y cierra una incidencia (D-46). Informes ficticios.
public sealed class IncidentRulesTests
{
    // Un informe en el que todo se ha medido y está bien.
    private static readonly Dictionary<string, string> Healthy = new()
    {
        ["disk.free_space C:"] = """{"total_bytes":100,"free_bytes":50,"free_percent":50}""",
        ["disk.health physical-0"] = """{"health":"healthy"}""",
        ["memory.usage total"] = """{"total_bytes":100,"available_bytes":50,"used_percent":50}""",
        ["service.state Dnscache"] = """{"state":"running","start_mode":"auto"}""",
        ["network.adapter primary"] = """{"connected":true,"valid_address":true,"type":"ethernet"}""",
        ["network.gateway primary"] = """{"present":true,"reachable":true}""",
        ["network.connectivity windows"] = """{"level":"internet"}""",
        ["dns.resolve probe-1"] = """{"resolved":true,"outcome":"resolved"}""",
        ["dns.resolve probe-2"] = """{"resolved":true,"outcome":"resolved"}""",
    };

    public static TheoryData<string, string, string> Rules => new()
    {
        { "disk.low_space", "C:", "disk.free_space C:" },
        { "disk.unhealthy", "physical-0", "disk.health physical-0" },
        { "memory.low_available", "total", "memory.usage total" },
        { "service.stopped", "Dnscache", "service.state Dnscache" },
        { "network.disconnected", "primary", "network.adapter primary" },
        { "network.no_internet", "windows", "network.connectivity windows" },
        { "dns.internal_failed", "internal", "dns.resolve probe-1" },
        { "dns.external_failed", "external", "dns.resolve probe-1" },
        { "dns.resolution_failed", "all", "dns.resolve probe-1" },
        { "dns.name_failed", "probe-1", "dns.resolve probe-1" },
    };

    [Theory]
    [MemberData(nameof(Rules))]
    public void Hacen_falta_dos_informes_correctos_seguidos(string rule, string target, string check)
    {
        _ = check;
        Assert.Equal(IncidentStep.Healthy, Step(rule, target, Healthy, healthy: 0));
        Assert.Equal(IncidentStep.Resolve, Step(rule, target, Healthy, healthy: 1));
    }

    // Lo que no se mide no cierra nada, y además rompe la racha.
    [Theory]
    [MemberData(nameof(Rules))]
    public void Sin_medir_no_se_cierra(string rule, string target, string check)
    {
        var missing = new Dictionary<string, string>(Healthy);
        missing.Remove(check);
        // Falta uno de dos nombres DNS: el otro basta para saber que el DNS funciona.
        if (rule is not ("dns.internal_failed" or "dns.external_failed" or "dns.resolution_failed"))
        {
            Assert.Equal(IncidentStep.Unknown, Step(rule, target, missing, healthy: 1));
        }
        foreach (var status in new[] { "timeout", "error", "not_permitted", "not_supported" })
        {
            Assert.Equal(IncidentStep.Unknown, Step(rule, target, new(Healthy) { [check] = status }, healthy: 1));
        }
    }

    [Theory]
    [InlineData("disk.unhealthy", "physical-0", "disk.health physical-0", """{"health":"unknown"}""")]
    [InlineData("service.stopped", "Dnscache", "service.state Dnscache", """{"state":"running","start_mode":"unknown"}""")]
    [InlineData("network.disconnected", "primary", "network.adapter primary", """{"connected":true,"valid_address":false,"type":"wifi"}""")]
    [InlineData("network.no_internet", "windows", "network.connectivity windows", """{"level":"local"}""")]
    [InlineData("dns.name_failed", "probe-1", "dns.resolve probe-1", """{"resolved":false,"outcome":"timeout"}""")]
    // Un nombre falla y el agente no lo señala: no espera Internet, así que no ha evaluado los externos.
    [InlineData("dns.external_failed", "external", "dns.resolve probe-1", """{"resolved":false,"outcome":"timeout"}""")]
    public void Un_valor_que_no_demuestra_nada_no_cierra(string rule, string target, string check, string values) =>
        Assert.Equal(IncidentStep.Unknown, Step(rule, target, new(Healthy) { [check] = values }, healthy: 1));

    // Con el equipo desconectado, el agente deja de señalar lo demás: su silencio no prueba nada.
    [Theory]
    [InlineData("network.no_internet", "windows")]
    [InlineData("network.gateway_unreachable", "primary")]
    [InlineData("dns.internal_failed", "internal")]
    [InlineData("dns.external_failed", "external")]
    [InlineData("dns.resolution_failed", "all")]
    public void Otra_averia_de_red_no_cierra_las_que_oculta(string rule, string target) =>
        Assert.Equal(IncidentStep.Unknown, Step(rule, target, Healthy, healthy: 1, ("network.disconnected", "primary", "critical")));

    [Fact]
    public void La_puerta_de_enlace_se_cierra_si_responde_o_si_hay_Internet()
    {
        const string silent = """{"present":true,"reachable":false}""";
        var local = new Dictionary<string, string>(Healthy) { ["network.connectivity windows"] = """{"level":"local"}""" };

        Assert.Equal(IncidentStep.Healthy, Step("network.gateway_unreachable", "primary", local, 0));
        Assert.Equal(IncidentStep.Healthy, Step("network.gateway_unreachable", "primary", new(Healthy) { ["network.gateway primary"] = silent }, 0));
        Assert.Equal(IncidentStep.Unknown, Step("network.gateway_unreachable", "primary", new(local) { ["network.gateway primary"] = silent }, 0));
    }

    [Fact]
    public void Un_problema_nuevo_abre_y_uno_conocido_reinicia_la_racha()
    {
        var known = new OpenIncident(Guid.NewGuid(), new("disk.low_space", "C:"), 1);

        var changes = Evaluate(Healthy, [known], ("disk.low_space", "C:", "warning"), ("disk.low_space", "D:", "critical"));

        Assert.Equal([new(IncidentStep.Seen, known.Problem, known, Severity.Warning), new(IncidentStep.Open, new("disk.low_space", "D:"), null, Severity.Critical)], changes);
    }

    [Fact]
    public void Un_hallazgo_repetido_cuenta_una_vez_con_la_mayor_gravedad() =>
        Assert.Equal(Severity.Critical, Assert.Single(Evaluate(Healthy, [],
            ("disk.low_space", "C:", "warning"), ("disk.low_space", "C:", "critical"), ("disk.low_space", "C:", "warning"))).Severity);

    [Fact]
    public void Una_regla_desconocida_nunca_se_cierra_sola() => Assert.Equal(IncidentStep.Unknown, Step("futura.regla", "x", Healthy, 1));

    [Theory]
    [InlineData(0, 0)]
    [InlineData(5, 5)]
    [InlineData(6, 0)]
    [InlineData(-1500, -1500)]
    [InlineData(-1501, 0)]
    [InlineData(525_600, 0)]
    public void Un_reloj_que_no_es_creible_se_sustituye_por_la_hora_de_recepcion(int minutes, int expected)
    {
        var received = new DateTimeOffset(2026, 12, 24, 12, 0, 0, TimeSpan.Zero);

        Assert.Equal(received.AddMinutes(expected), ReportClock.Effective(received.AddMinutes(minutes), received));
    }

    // --- Texto del ticket ---

    // Los objetos que no son un disco ni un servicio no salen de KERASS.
    [Theory]
    [InlineData("disk.low_space", "C:", true)]
    [InlineData("disk.low_space", "SECRETO", false)]
    [InlineData("disk.unhealthy", "SECRETO", false)]
    [InlineData("memory.low_available", "SECRETO", false)]
    [InlineData("service.stopped", "Spooler", true)]
    [InlineData("network.disconnected", "SECRETO", false)]
    [InlineData("network.no_internet", "SECRETO", false)]
    [InlineData("network.gateway_unreachable", "SECRETO", false)]
    [InlineData("dns.internal_failed", "SECRETO", false)]
    [InlineData("dns.external_failed", "SECRETO", false)]
    [InlineData("dns.resolution_failed", "SECRETO", false)]
    [InlineData("dns.name_failed", "SECRETO", false)]
    [InlineData("futura.regla", "SECRETO", false)]
    public void El_ticket_solo_nombra_discos_y_servicios(string rule, string target, bool shown)
    {
        var ticket = TicketText.For("KERASS-0123456789AB", new(rule, target), "Recepción 2", new(2026, 12, 24, 9, 5, 0, TimeSpan.Zero));

        Assert.StartsWith("[KERASS-0123456789AB] Crítico: ", ticket.Title);
        Assert.EndsWith(" en Recepción 2", ticket.Title);
        Assert.Equal(shown, ticket.Title.Contains(target));
        Assert.Equal(shown, ticket.Description.Contains(target));
        Assert.Contains("Detectado: 24/12/2026 09:05 UTC\n", ticket.Description);
        Assert.DoesNotContain("\r", ticket.Description);
    }

    [Theory]
    [InlineData("a")]
    [InlineData("😀")]
    public void Un_titulo_largo_se_recorta_sin_partir_caracteres(string letter)
    {
        var alias = string.Concat(Enumerable.Repeat(letter, 100 / letter.Length));
        for (var length = 60; length <= 80; length++)
        {
            var ticket = TicketText.For("KERASS-0123456789AB", new("service.stopped", new('s', length)), alias, default);

            Assert.InRange(ticket.Title.Length, 199, 200);
            Assert.DoesNotContain('\uFFFD', System.Text.Encoding.UTF8.GetString(System.Text.Encoding.UTF8.GetBytes(ticket.Title)));
            Assert.Contains(alias, ticket.Description);
        }
    }

    private static IncidentStep Step(string rule, string target, Dictionary<string, string> checks, int healthy, params (string, string, string)[] findings) =>
        Evaluate(checks, [new(Guid.NewGuid(), new(rule, target), healthy)], findings).Single(change => change.Incident is not null).Step;

    // El valor de cada comprobación son sus medidas o, si no es un objeto, el estado de lo que no se pudo medir.
    private static IReadOnlyList<IncidentChange> Evaluate(Dictionary<string, string> checks, OpenIncident[] open, params (string Rule, string Target, string Severity)[] findings)
    {
        var report = new JsonObject
        {
            ["checks"] = new JsonArray([.. checks.Select(check =>
            {
                var item = new JsonObject { ["id"] = check.Key.Split(' ')[0], ["target"] = check.Key.Split(' ')[1] };
                if (check.Value.StartsWith('{')) { (item["status"], item["values"]) = ("ok", JsonNode.Parse(check.Value)); }
                else { (item["status"], item["error_code"]) = (check.Value, "FICTICIO"); }
                return (JsonNode)item;
            })]),
            ["findings"] = new JsonArray([.. findings.Select(finding =>
                (JsonNode)new JsonObject { ["rule"] = finding.Rule, ["rule_version"] = 1, ["target"] = finding.Target, ["severity"] = finding.Severity })]),
        };
        using var document = JsonDocument.Parse(report.ToJsonString());
        return IncidentRules.Evaluate(document.RootElement, open);
    }
}
