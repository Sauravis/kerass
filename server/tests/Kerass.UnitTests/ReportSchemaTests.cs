using System.Text.Json;
using System.Text.Json.Nodes;
using Json.Schema;
using Xunit;

namespace Kerass.UnitTests;

// Comprueba contracts/report.schema.json con los ejemplos del repositorio.
public sealed class ReportSchemaTests
{
    private static readonly string Contracts = Environment.GetEnvironmentVariable("KERASS_CONTRACTS_DIR")
        ?? throw new InvalidOperationException("Falta KERASS_CONTRACTS_DIR: ejecuta las pruebas con Docker Compose.");

    private static readonly JsonSchema Schema = JsonSchema.FromText(File.ReadAllText(Path.Combine(Contracts, "report.schema.json")));

    // Cada informe inválido y el lugar exacto donde debe detectarse su único defecto.
    public static TheoryData<string, string> InvalidReports => new()
    {
        { "missing-report-id", "" },
        { "missing-measurement", "/checks/0/values" },
        { "unsupported-major-version", "/schema_version" },
        { "unsupported-minor-version", "/schema_version" },
        { "invalid-report-id", "/report_id" },
        { "invalid-collected-at", "/collected_at" },
        { "unknown-root-field", "/computer_name" },
        { "unknown-measurement", "/checks/0/values/volume_label" },
        { "unknown-check", "/checks/0/id" },
        { "text-instead-of-number", "/checks/0/values/free_bytes" },
        { "negative-number", "/checks/0/values/free_bytes" },
        { "target-with-path", "/checks/0/target" },
        { "unknown-status", "/checks/1/status" },
        { "ok-without-values", "/checks/0" },
        { "error-without-code", "/checks/1" },
        { "error-with-values", "/checks/1/values" },
        { "free-text-error-code", "/checks/1/error_code" },
        { "empty-checks", "/checks" },
        { "findings-not-a-list", "/findings" },
        { "unknown-severity", "/findings/0/severity" },
    };

    public static TheoryData<string> ValidReports => new(Names("examples"));

    // Campos que el agente puede omitir.
    public static TheoryData<string, string> OptionalValues => new()
    {
        { "network.adapter", "dhcp_enabled" },
        { "network.gateway", "reachable" },
        { "network.gateway", "duration_ms" },
        { "dns.resolve", "duration_ms" },
    };

    [Theory]
    [MemberData(nameof(ValidReports))]
    public void Acepta_los_ejemplos_validos(string name) => Assert.Empty(Errors(Load("examples", name)));

    [Theory]
    [MemberData(nameof(InvalidReports))]
    public void Rechaza_cada_ejemplo_invalido_por_su_defecto(string name, string location)
    {
        var errors = Errors(Load("invalid", name));

        Assert.Contains(location, errors);
        // Un fallo en otra rama del informe indicaría que el ejemplo tiene más de un defecto.
        Assert.All(errors, error => Assert.True(location.StartsWith(error, StringComparison.Ordinal), $"Fallo inesperado en '{error}'"));
    }

    [Fact]
    public void Todos_los_ejemplos_invalidos_se_comprueban() =>
        Assert.Equal(Names("invalid").Order(), InvalidReports.Select(row => row.Data.Item1).Order());

    [Fact]
    public void Quitar_cualquier_campo_hace_invalido_el_informe_salvo_los_opcionales()
    {
        var optional = OptionalValues.Select(row => row.Data).ToHashSet();
        var reviewed = 0;
        foreach (var name in Names("examples"))
        {
            foreach (var path in ObjectPaths(Load("examples", name)))
            {
                foreach (var field in Resolve(Load("examples", name), path).AsObject().Select(property => property.Key).ToList())
                {
                    var report = Load("examples", name);
                    var owner = Resolve(report, path).AsObject();
                    var checkId = (string?)(owner.Parent as JsonObject)?["id"] ?? "";
                    owner.Remove(field);

                    var valid = Errors(report).Count == 0;

                    Assert.True(valid == optional.Contains((checkId, field)), $"{name}: {string.Join('/', path)}/{field} (válido: {valid})");
                    reviewed++;
                }
            }
        }
        Assert.True(reviewed > 100, "Se han revisado muy pocos campos.");
    }

    [Theory]
    [MemberData(nameof(OptionalValues))]
    public void Acepta_que_falte_un_campo_opcional(string checkId, string field)
    {
        var report = Load("examples", "report-ok");
        var values = report["checks"]!.AsArray().First(check => (string?)check!["id"] == checkId)!["values"]!.AsObject();

        Assert.True(values.Remove(field), "El ejemplo ya no contiene el campo.");
        Assert.Empty(Errors(report));
    }

    [Fact]
    public void Acepta_lo_que_el_agente_no_garantiza()
    {
        var report = Load("examples", "report-ok");
        var checks = report["checks"]!.AsArray();
        checks.Add(checks[0]!.DeepClone());                    // Comprobación repetida.
        checks[1]!["values"]!["max_percent"] = 100.5;          // Porcentaje mayor que 100.
        report["overall_status"] = "critical";                 // Estado que no se deduce de los hallazgos.
        report["agent_health"]!["queued_reports"] = 3;         // Hoy siempre es cero, pero el campo existe.

        Assert.Empty(Errors(report));
    }

    [Theory]
    [InlineData("report_id")]
    [InlineData("collected_at")]
    public void Rechaza_un_salto_de_linea_al_final_de_un_texto(string field)
    {
        var report = Load("examples", "report-ok");
        report[field] = (string)report[field]! + "\n";

        Assert.Contains("/" + field, Errors(report));
    }

    private static string[] Names(string folder) =>
        [.. Directory.GetFiles(Path.Combine(Contracts, folder), "*.json").Select(file => Path.GetFileNameWithoutExtension(file)).Order()];

    private static JsonNode Load(string folder, string name) =>
        JsonNode.Parse(File.ReadAllText(Path.Combine(Contracts, folder, name + ".json")))!;

    // Lugares del informe que incumplen el esquema; vacío si es válido.
    private static HashSet<string> Errors(JsonNode report)
    {
        var result = Schema.Evaluate(JsonSerializer.SerializeToElement(report), new EvaluationOptions { OutputFormat = OutputFormat.List });
        if (result.IsValid) { return []; }
        var errors = (result.Details ?? []).Append(result)
            .Where(detail => !detail.IsValid && detail.Errors is { Count: > 0 })
            // Una condición "if" que no se cumple no es un error: solo indica que esa regla no se aplica.
            .Where(detail => !detail.EvaluationPath.ToString().Split('/').Contains("if"))
            .Select(detail => detail.InstanceLocation.ToString())
            .ToHashSet();
        Assert.NotEmpty(errors);
        return errors;
    }

    private static IEnumerable<object[]> ObjectPaths(JsonNode node, params object[] path)
    {
        if (node is JsonObject item)
        {
            yield return path;
            foreach (var (key, child) in item)
            {
                if (child is null) { continue; }
                foreach (var found in ObjectPaths(child, [.. path, key])) { yield return found; }
            }
        }
        else if (node is JsonArray list)
        {
            for (var i = 0; i < list.Count; i++)
            {
                foreach (var found in ObjectPaths(list[i]!, [.. path, i])) { yield return found; }
            }
        }
    }

    private static JsonNode Resolve(JsonNode node, object[] path) =>
        path.Aggregate(node, (current, step) => step is int index ? current[index]! : current[(string)step]!);
}
