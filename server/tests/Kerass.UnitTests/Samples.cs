using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Kerass.Core;

namespace Kerass.UnitTests;

// Acceso a los ejemplos de contracts/ para las pruebas de Kerass.Core.
internal static class Samples
{
    public static readonly string Contracts = Environment.GetEnvironmentVariable("KERASS_CONTRACTS_DIR")
        ?? throw new InvalidOperationException("Falta KERASS_CONTRACTS_DIR: ejecuta las pruebas con Docker Compose.");

    public static string[] Names(string folder) =>
        [.. Directory.GetFiles(Path.Combine(Contracts, folder), "*.json").Select(file => Path.GetFileNameWithoutExtension(file)).Order()];

    public static byte[] Bytes(string folder, string name) => File.ReadAllBytes(Path.Combine(Contracts, folder, name + ".json"));

    public static string Text(string folder, string name) => Encoding.UTF8.GetString(Bytes(folder, name));

    public static JsonNode Report() => JsonNode.Parse(Bytes("examples", "report-ok"))!;

    // Aplica solo el esquema, sin los límites ni la semántica del validador completo.
    public static List<ReportError> Evaluate(ContractSchema schema, JsonElement report, int maxErrors = 20) =>
        schema.Evaluate(report, maxErrors, new Deadline(TimeProvider.System, TimeSpan.FromMinutes(1)));

    // Todos los lugares de un informe, incluida la raíz. Cada paso es un nombre de campo o una posición.
    public static IEnumerable<object[]> Paths(JsonNode? node, params object[] path)
    {
        yield return path;
        if (node is JsonObject item)
        {
            foreach (var (key, child) in item)
            {
                foreach (var found in Paths(child, [.. path, key])) { yield return found; }
            }
        }
        else if (node is JsonArray list)
        {
            for (var i = 0; i < list.Count; i++)
            {
                foreach (var found in Paths(list[i], [.. path, i])) { yield return found; }
            }
        }
    }

    public static JsonNode? At(JsonNode? node, IEnumerable<object> path) =>
        path.Aggregate(node, (current, step) => step is int index ? current![index] : current![(string)step]);

    public static void Replace(JsonNode report, object[] path, JsonNode? value)
    {
        var owner = At(report, path[..^1])!;
        if (path[^1] is int index) { owner[index] = value; } else { owner[(string)path[^1]] = value; }
    }

    public static string Pointer(object[] path) => string.Concat(path.Select(step => "/" + step));
}
