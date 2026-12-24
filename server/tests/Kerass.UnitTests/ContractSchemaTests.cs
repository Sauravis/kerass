using System.Text;
using System.Text.Json;
using Kerass.Core;
using Xunit;

namespace Kerass.UnitTests;

// Comprueba el intérprete: qué construcciones admite y que falla ante las demás.
public sealed class ContractSchemaTests
{
    private const string End = @"(?![\\s\\S])";   // Escrito como aparece dentro de un JSON.

    private static ContractSchema Parse(string property, string rootExtra = "") => ContractSchema.Parse(Encoding.UTF8.GetBytes($$"""
        {
          "$schema": "https://json-schema.org/draft/2020-12/schema",
          "properties": { "schema_version": { "const": "1.0" }, "x": {{property}} }
          {{rootExtra}}
        }
        """), TimeSpan.FromSeconds(1));

    [Fact]
    public void El_esquema_incrustado_es_identico_al_del_repositorio()
    {
        Assert.Equal(File.ReadAllBytes(Path.Combine(Samples.Contracts, "report.schema.json")), ContractSchema.EmbeddedBytes());
        Assert.Equal("1.0", ContractSchema.Load().Version);
    }

    [Theory]
    [InlineData("""{ "maximum": 5 }""")]
    [InlineData("""{ "format": "uuid" }""")]
    [InlineData("""{ "anyOf": [] }""")]
    [InlineData("""{ "not": {} }""")]
    [InlineData("""{ "maxLength": 5 }""")]
    [InlineData("""{ "Type": "string" }""")]
    [InlineData("""{ "$defs": {} }""")]
    [InlineData("""{ "$id": "urn:x" }""")]
    [InlineData("""{ "type": ["string", "null"] }""")]
    [InlineData("""{ "type": "null" }""")]
    [InlineData("""{ "const": 1 }""")]
    [InlineData("""{ "enum": ["a", null] }""")]
    [InlineData("""{ "const": "a", "enum": ["a"] }""")]
    [InlineData("""{ "additionalProperties": true }""")]
    [InlineData("""{ "additionalProperties": { "type": "string" } }""")]
    [InlineData("""{ "minimum": -1 }""")]
    [InlineData("""{ "minimum": 0.5 }""")]
    [InlineData("""{ "minItems": "1" }""")]
    [InlineData("""{ "then": {} }""")]
    [InlineData("""{ "else": {} }""")]
    [InlineData("""{ "$ref": "https://example.com/otro.json" }""")]
    [InlineData("""{ "$ref": "#/$defs/no-existe" }""")]
    [InlineData("""{ "properties": { "a/b": {} } }""")]
    [InlineData("""{ "items": { "properties": { "a": { "if": { "allOf": [{ "maximum": 5 }] } } } } }""")]
    [InlineData("true")]
    [InlineData("[]")]
    public void Una_construccion_no_prevista_impide_cargar(string property) => Assert.Throws<NotSupportedException>(() => Parse(property));

    [Theory]
    [InlineData("^a$")]                       // En .NET deja pasar un salto de línea final.
    [InlineData("a" + End)]
    [InlineData(@"^\\d+" + End)]            // En .NET incluye cifras de otros alfabetos.
    [InlineData(@"^\\w+" + End)]
    [InlineData(@"^[\\s]+" + End)]
    [InlineData("^.+" + End)]
    [InlineData("^a$|b" + End)]
    [InlineData("^(?i)a" + End)]
    [InlineData("^[a-z-[aeiou]]+" + End)]     // Resta de listas: solo existe en .NET.
    [InlineData("^a|b" + End)]                // Cada parte tendría solo uno de los dos extremos.
    [InlineData("^[^a]" + End)]               // Un emoji cuenta como uno o como dos caracteres.
    [InlineData("^é" + End)]
    [InlineData("^[à-ü]+" + End)]
    [InlineData("^(a+)+" + End)]
    [InlineData("^a*" + End)]
    [InlineData("^a+?" + End)]
    [InlineData("^a{2,}" + End)]
    [InlineData("^a{3,1}" + End)]             // Mal escritos: .NET no los acepta.
    [InlineData("^[z-a]" + End)]
    [InlineData("^a{99999999999}" + End)]
    [InlineData("^" + End)]
    [InlineData("")]
    public void Un_patron_que_podria_significar_otra_cosa_impide_cargar(string pattern) =>
        Assert.Throws<NotSupportedException>(() => Parse($$"""{ "pattern": "{{pattern}}" }"""));

    [Theory]
    [InlineData("^[a-z]{2,3}-[0-9]+" + End, "ab-1", "abcd-1")]
    [InlineData(@"^a\\.b" + End, "a.b", "axb")]
    [InlineData("^[A-Z.:$ -]{2}" + End, "$-", "$_")]
    public void Un_patron_admitido_hace_lo_que_dice(string pattern, string valid, string invalid)
    {
        var schema = Parse($$"""{ "pattern": "{{pattern}}" }""");
        using var good = JsonDocument.Parse($$"""{ "x": "{{valid}}" }""");
        using var bad = JsonDocument.Parse($$"""{ "x": "{{invalid}}" }""");

        Assert.Empty(Samples.Evaluate(schema, good.RootElement));
        Assert.Equal("pattern_mismatch", Assert.Single(Samples.Evaluate(schema, bad.RootElement)).Code);
    }

    [Fact]
    public void Otros_defectos_del_esquema_impiden_cargar()
    {
        // Una definición con una construcción desconocida, aunque nadie la use.
        Assert.Throws<NotSupportedException>(() => Parse("{}", """, "$defs": { "sin-usar": { "maximum": 5 } }"""));
        Assert.Throws<NotSupportedException>(() => Parse("{}", """, "$defs": { "a": { "$ref": "#/$defs/b" }, "b": { "$ref": "#/$defs/a" } }"""));
        // Una clave repetida ocultaría una de las dos reglas.
        Assert.ThrowsAny<JsonException>(() => Parse("""{ "type": "string", "type": "number" }"""));
        // Otro dialecto podría dar otro significado a las mismas palabras.
        Assert.Throws<NotSupportedException>(() => ContractSchema.Parse("{}"u8.ToArray(), TimeSpan.FromSeconds(1)));
    }

    [Fact]
    public void Un_solo_objeto_tampoco_supera_el_maximo_de_errores()
    {
        using var report = JsonDocument.Parse("{}");   // Le faltan los nueve campos obligatorios.

        Assert.Equal(9, Samples.Evaluate(ContractSchema.Load(), report.RootElement).Count);
        Assert.Equal(3, Samples.Evaluate(ContractSchema.Load(), report.RootElement, 3).Count);
    }

    [Fact]
    public void Los_patrones_reales_no_son_lentos_con_textos_hostiles()
    {
        var validator = new ReportValidator();
        // Un cuarto de millón de caracteres que casi cumplen el patrón.
        foreach (var (field, text) in new[] { ("version", new string('1', 250_000)), ("runtime", "powershell-" + new string('1', 250_000)) })
        {
            var report = Samples.Report();
            report["agent"]![field] = text;

            var error = Assert.Single(validator.Validate(Encoding.UTF8.GetBytes(report.ToJsonString())).Errors);

            Assert.Equal(new ReportError(ErrorKind.Contract, "pattern_mismatch", "/agent/" + field), error);
        }
    }
}
