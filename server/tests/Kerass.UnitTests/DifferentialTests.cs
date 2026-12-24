using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Json.Schema;
using Kerass.Core;
using Xunit;

namespace Kerass.UnitTests;

// JsonSchema.Net hace de árbitro. El intérprete propio debe dar siempre el mismo resultado, y el validador completo
// solo puede ser más estricto en lo previsto. Los límites, la privacidad y la lectura del JSON se prueban aparte,
// en ReportValidatorTests y TimeoutTests: el árbitro no opina sobre ellos.
public sealed class DifferentialTests
{
    // La biblioteca no admite dos esquemas con el mismo $id en un programa, y ReportSchemaTests ya usa el original.
    private static readonly JsonSchema Reference = JsonSchema.FromText(
        File.ReadAllText(Path.Combine(Samples.Contracts, "report.schema.json")).Replace("urn:kerass:report:1.0", "urn:kerass:arbitro"));
    private static readonly ContractSchema Own = ContractSchema.Load();
    private static readonly ReportValidator Validator = new();

    private static readonly string[] Replacements =
    [
        "null", "true", "false", "0", "-1", "1", "1.0", "1.5", "1e3", "1e400", "-0.0", "[]", "{}", "[1]", "{\"a\":1}",
        "\"\"", "\"x\"", "\"X\"", "\"ok\"", "\"error\"", "\"warning\"", "\"1.0\"", "\"1.0\\n\"", "\"C:\\n\"", "\"healthy\"", "\"dns.resolve\"", "\"cpu.info\"",
        "\"2027-02-30T09:30:00Z\"", "\"11111111-1111-1111-1111-111111111111\"", "\"\\u212a\"",
    ];

    [Fact]
    public void Coincide_con_el_arbitro_en_todas_las_variantes_de_los_ejemplos()
    {
        int valid = 0, invalid = 0, stricter = 0;
        var distinct = new HashSet<string>();
        foreach (var folder in new[] { "examples", "invalid" })
        {
            foreach (var name in Samples.Names(folder))
            {
                var original = JsonNode.Parse(Samples.Bytes(folder, name))!;
                Compare(original, $"{folder}/{name}");
                foreach (var path in Samples.Paths(original).ToList())
                {
                    var place = $"{folder}/{name}{Samples.Pointer(path)}";
                    if (Samples.At(original, path) is JsonObject)
                    {
                        var extended = original.DeepClone();
                        Samples.At(extended, path)!["campo_nuevo"] = 1;
                        Compare(extended, place + " + campo");
                    }
                    if (path.Length == 0) { continue; }

                    var reduced = original.DeepClone();
                    var owner = Samples.At(reduced, path[..^1]);
                    if (path[^1] is int index) { owner!.AsArray().RemoveAt(index); } else { owner!.AsObject().Remove((string)path[^1]); }
                    Compare(reduced, place + " quitado");

                    foreach (var replacement in Replacements)
                    {
                        var changed = original.DeepClone();
                        Samples.Replace(changed, path, JsonNode.Parse(replacement));
                        Compare(changed, $"{place} = {replacement}", Stricter(Samples.Pointer(path), replacement));
                    }
                }
            }
        }
        // Algunas variantes coinciden entre sí: por ejemplo, al sustituir un valor por el que ya tenía.
        TestContext.Current.SendDiagnosticMessage(
            $"Comparaciones: {valid + invalid} ({valid} válidas y {invalid} inválidas para el árbitro); informes distintos: {distinct.Count}; rechazos previstos: {stricter}.");
        Assert.True(valid > 500 && invalid > 5_000, $"Muy pocas variantes: {valid} válidas y {invalid} inválidas.");

        void Compare(JsonNode report, string description, ReportError? expectedError = null)
        {
            var text = report.ToJsonString();
            distinct.Add(text);
            using var document = JsonDocument.Parse(text);
            var expected = Reference.Evaluate(document.RootElement).IsValid;
            var actual = Samples.Evaluate(Own, document.RootElement).Count == 0;
            Assert.True(expected == actual, $"{description}: árbitro {expected}, propio {actual}");

            var errors = Validator.Validate(Encoding.UTF8.GetBytes(text)).Errors;
            if (!expected)
            {
                invalid++;
                Assert.True(errors.Count > 0, $"{description}: el validador acepta lo que el esquema rechaza");
                return;
            }
            valid++;
            if (expectedError is not null) { stricter++; }
            ReportError[] allowed = expectedError is null ? [] : [expectedError];
            Assert.True(allowed.SequenceEqual(errors), $"{description}: rechazo no previsto: {string.Join(", ", errors)}");
        }
    }

    // El error que debe dar el validador en una variante que el esquema acepta, o null si también debe aceptarla.
    private static ReportError? Stricter(string pointer, string replacement) => (pointer, replacement) switch
    {
        ("/collected_at", "\"2027-02-30T09:30:00Z\"") => new(ErrorKind.Semantic, "date_not_real", pointer),
        (_, "1e400") => new(ErrorKind.Semantic, "number_out_of_range", pointer),
        _ => null,
    };

    // Rechazos deliberados de informes que el esquema acepta: fecha imposible, número fuera de rango y demasiados
    // elementos. Hay otros que el árbitro no puede juzgar, porque recibe el JSON ya leído: tamaño, claves
    // repetidas, textos dañados y plazo agotado.
    [Theory]
    [InlineData("/collected_at", "\"2027-02-30T09:30:00Z\"", "date_not_real")]
    [InlineData("/system/os_build", "9223372036854775808", "number_out_of_range")]
    public void Diferencias_previstas_en_un_campo(string pointer, string value, string code)
    {
        var report = Samples.Report();
        Samples.Replace(report, [.. pointer[1..].Split('/')], JsonNode.Parse(value));

        AssertStricter(report, code);
    }

    [Theory]
    [InlineData("checks")]
    [InlineData("findings")]
    public void Diferencia_prevista_en_el_numero_de_elementos(string list)
    {
        var report = JsonNode.Parse(Samples.Bytes("examples", "report-problems"))!;
        var items = report[list]!.AsArray();
        while (items.Count < 201) { items.Add(items[0]!.DeepClone()); }

        AssertStricter(report, "too_many_items");
    }

    private static void AssertStricter(JsonNode report, string code)
    {
        var text = report.ToJsonString();
        using var document = JsonDocument.Parse(text);

        Assert.True(Reference.Evaluate(document.RootElement).IsValid);
        Assert.Equal(code, Assert.Single(Validator.Validate(Encoding.UTF8.GetBytes(text)).Errors).Code);
    }
}
