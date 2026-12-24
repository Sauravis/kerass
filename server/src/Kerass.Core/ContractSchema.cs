using System.Text.Json;
using System.Text.RegularExpressions;

namespace Kerass.Core;

// Intérprete limitado de JSON Schema: entiende solo lo que usa contracts/report.schema.json.
// Ante cualquier otra construcción falla al cargar, para no ignorar nunca una regla en silencio.
internal sealed class ContractSchema
{
    private const string Dialect = "https://json-schema.org/draft/2020-12/schema";
    private const string ReferencePrefix = "#/$defs/";

    // Gramática de los patrones admitidos: "^", una serie de piezas y el final (?![\s\S]). Una pieza es un carácter
    // corriente, "\." o una lista como [a-z], seguida o no de "+", "{n}" o "{n,m}".
    private static readonly Regex SupportedPattern = new(
        @"\A\^(?:(?:[A-Za-z0-9_: -]|\\\.|\[[A-Za-z0-9_.:$ -]+\])(?:\+|\{[0-9]+(?:,[0-9]+)?\})?)+\(\?!\[\\s\\S\]\)\z",
        RegexOptions.CultureInvariant, ReportLimits.MaxPatternTime);

    private readonly TimeSpan patternTimeout;
    private readonly JsonElement definitions;
    // Una definición con valor null se está leyendo todavía: volver a encontrarla es una referencia circular.
    private readonly Dictionary<string, Rule?> compiled = [];
    private readonly Rule root;

    // Versión del contrato, leída del propio esquema.
    public string Version { get; }

    // Un trozo del esquema, ya leído. Lo que no indica queda vacío.
    private sealed class Rule
    {
        public bool Forbidden;
        public Rule? Reference;
        public string? Type;
        public HashSet<string>? Allowed;
        public Regex? Pattern;
        public int? Minimum;
        public int MinItems;
        public Rule? Items;
        public bool Closed;
        public string[] Required = [];
        public Dictionary<string, Rule> Properties = [];
        public Rule? If, Then, Else;
        public List<Rule> AllOf = [];
    }

    private ContractSchema(JsonElement schema, TimeSpan timeout)
    {
        patternTimeout = timeout;
        if (!schema.TryGetProperty("$schema", out var dialect) || dialect.GetString() != Dialect) { throw Unsupported("$schema"); }
        // Se leen todas las definiciones, también las que nadie use: un error en ellas debe verse al cargar.
        if (schema.TryGetProperty("$defs", out definitions))
        {
            foreach (var definition in definitions.EnumerateObject()) { Definition(definition.Name); }
        }
        root = Compile(schema, isRoot: true);
        Version = root.Properties.GetValueOrDefault("schema_version")?.Allowed?.SingleOrDefault() ?? throw Unsupported("schema_version sin const");
    }

    public static byte[] EmbeddedBytes()
    {
        using var stream = typeof(ContractSchema).Assembly.GetManifestResourceStream("report.schema.json")!;
        using var copy = new MemoryStream();
        stream.CopyTo(copy);
        return copy.ToArray();
    }

    public static ContractSchema Load() => Parse(EmbeddedBytes(), ReportLimits.MaxPatternTime);

    public static ContractSchema Parse(ReadOnlyMemory<byte> json, TimeSpan patternTimeout)
    {
        using var document = JsonDocument.Parse(json, new JsonDocumentOptions { AllowDuplicateProperties = false });
        return new ContractSchema(document.RootElement, patternTimeout);
    }

    private static NotSupportedException Unsupported(string construction) =>
        new($"El intérprete del contrato no admite esta construcción del esquema: {construction}");

    // --- Lectura del esquema -------------------------------------------------

    private Rule Definition(string name)
    {
        if (compiled.TryGetValue(name, out var known)) { return known ?? throw Unsupported($"referencia circular a {name}"); }
        if (definitions.ValueKind != JsonValueKind.Object || !definitions.TryGetProperty(name, out var definition)) { throw Unsupported($"referencia a {name}, que no existe"); }
        compiled[name] = null;
        var rule = Compile(definition);
        compiled[name] = rule;
        return rule;
    }

    private Rule Compile(JsonElement schema, bool isRoot = false)
    {
        // "false" significa que ese campo no puede aparecer.
        if (schema.ValueKind == JsonValueKind.False) { return new Rule { Forbidden = true }; }
        if (schema.ValueKind != JsonValueKind.Object) { throw Unsupported($"un esquema de tipo {schema.ValueKind}"); }

        var rule = new Rule();
        foreach (var keyword in schema.EnumerateObject())
        {
            var value = keyword.Value;
            switch (keyword.Name)
            {
                case "title" or "description" or "$comment":
                case "$schema" or "$id" or "$defs" when isRoot:
                    break;
                case "$ref":
                    var target = value.GetString()!;
                    if (!target.StartsWith(ReferencePrefix, StringComparison.Ordinal)) { throw Unsupported($"$ref {target}"); }
                    rule.Reference = Definition(target[ReferencePrefix.Length..]);
                    break;
                case "type":
                    rule.Type = value.ValueKind == JsonValueKind.String ? value.GetString() : null;
                    if (rule.Type is not ("object" or "array" or "string" or "number" or "integer" or "boolean")) { throw Unsupported("type " + value.GetRawText()); }
                    break;
                case "const":
                    rule.Allowed = [Text(value, "const")];
                    break;
                case "enum":
                    rule.Allowed = value.EnumerateArray().Select(item => Text(item, "enum")).ToHashSet(StringComparer.Ordinal);
                    break;
                case "pattern":
                    rule.Pattern = CompilePattern(value.GetString()!);
                    break;
                case "minimum":
                    rule.Minimum = NonNegative(value, "minimum");
                    break;
                case "minItems":
                    rule.MinItems = NonNegative(value, "minItems");
                    break;
                case "items":
                    rule.Items = Compile(value);
                    break;
                case "additionalProperties" when value.ValueKind == JsonValueKind.False:
                    rule.Closed = true;
                    break;
                case "required":
                    rule.Required = [.. value.EnumerateArray().Select(item => Text(item, "required"))];
                    break;
                case "properties":
                    foreach (var property in value.EnumerateObject())
                    {
                        // Estos dos caracteres tienen un significado especial en la ruta de un error.
                        if (property.Name.AsSpan().ContainsAny('/', '~')) { throw Unsupported($"campo {property.Name}"); }
                        rule.Properties[property.Name] = Compile(property.Value);
                    }
                    break;
                case "if":
                    rule.If = Compile(value);
                    break;
                case "then":
                    rule.Then = Compile(value);
                    break;
                case "else":
                    rule.Else = Compile(value);
                    break;
                case "allOf":
                    rule.AllOf = [.. value.EnumerateArray().Select(item => Compile(item))];
                    break;
                default:
                    throw Unsupported(keyword.Name);
            }
        }
        if (rule.If is null && (rule.Then is not null || rule.Else is not null)) { throw Unsupported("then o else sin if"); }
        if (schema.TryGetProperty("const", out _) && schema.TryGetProperty("enum", out _)) { throw Unsupported("const junto a enum"); }
        return rule;
    }

    private static string Text(JsonElement value, string keyword) =>
        value.ValueKind == JsonValueKind.String ? value.GetString()! : throw Unsupported($"{keyword} con un valor que no es un texto");

    private static int NonNegative(JsonElement value, string keyword) =>
        value.ValueKind == JsonValueKind.Number && value.TryGetInt32(out var number) && number >= 0
            ? number : throw Unsupported($"{keyword} {value.GetRawText()}");

    // JSON Schema usa las expresiones regulares de JavaScript, que no son iguales que las de .NET: por ejemplo,
    // \d admite en .NET cifras de otros alfabetos y $ deja pasar un salto de línea final. En lugar de enumerar
    // las diferencias, solo se admite una gramática pequeña que significa lo mismo en los dos. Quedan fuera los
    // grupos, "|", "*", "?", las listas negadas y cualquier carácter que no sea ASCII, aunque algunos coincidan.
    private Regex CompilePattern(string pattern)
    {
        if (!SupportedPattern.IsMatch(pattern)) { throw Unsupported($"pattern {pattern}"); }
        try { return new Regex(pattern, RegexOptions.CultureInvariant, patternTimeout); }
        catch (ArgumentException) { throw Unsupported($"pattern {pattern}"); }   // Por ejemplo, [z-a] o {3,1}.
    }

    // --- Comprobación de un informe --------------------------------------------

    public List<ReportError> Evaluate(JsonElement report, int maxErrors, Deadline deadline)
    {
        var errors = new List<ReportError>();
        Apply(root, report, "", errors, maxErrors, deadline);
        return errors;
    }

    private static void Apply(Rule rule, JsonElement value, string path, List<ReportError> errors, int maxErrors, Deadline deadline)
    {
        deadline.Check();
        if (errors.Count >= maxErrors) { return; }
        void Fail(string code, string where)
        {
            if (errors.Count < maxErrors) { errors.Add(new ReportError(ErrorKind.Contract, code, where)); }
        }

        if (rule.Forbidden) { Fail("field_not_allowed", path); return; }
        // Con un tipo equivocado, el resto de comprobaciones solo añadiría errores repetidos.
        if (rule.Type is not null && !HasType(value, rule.Type)) { Fail("type_mismatch", path); return; }
        if (rule.Reference is not null) { Apply(rule.Reference, value, path, errors, maxErrors, deadline); }
        if (rule.Allowed is not null && !(value.ValueKind == JsonValueKind.String && rule.Allowed.Contains(value.GetString()!))) { Fail("value_not_allowed", path); }

        switch (value.ValueKind)
        {
            case JsonValueKind.String when rule.Pattern is not null:
                if (!Matches(rule.Pattern, value.GetString()!, path, deadline)) { Fail("pattern_mismatch", path); }
                break;

            case JsonValueKind.Number when rule.Minimum is not null:
                if (JsonNumber.IsNegative(value) || (value.TryGetDecimal(out var number) && number < rule.Minimum)) { Fail("below_minimum", path); }
                break;

            case JsonValueKind.Array:
                if (value.GetArrayLength() < rule.MinItems) { Fail("too_few_items", path); }
                if (rule.Items is null) { break; }
                var index = 0;
                foreach (var item in value.EnumerateArray()) { Apply(rule.Items, item, $"{path}/{index++}", errors, maxErrors, deadline); }
                break;

            case JsonValueKind.Object:
                foreach (var name in rule.Required)
                {
                    if (!value.TryGetProperty(name, out _)) { Fail("required_missing", $"{path}/{name}"); }
                }
                var hasUnknown = false;
                foreach (var property in value.EnumerateObject())
                {
                    if (rule.Properties.TryGetValue(property.Name, out var child)) { Apply(child, property.Value, $"{path}/{property.Name}", errors, maxErrors, deadline); }
                    else { hasUnknown |= rule.Closed; }
                }
                // Un solo error por objeto, situado en él: el nombre recibido no se repite.
                if (hasUnknown) { Fail("unknown_field", path); }
                break;
        }

        foreach (var part in rule.AllOf) { Apply(part, value, path, errors, maxErrors, deadline); }

        if (rule.If is not null)
        {
            // La condición se prueba aparte: que no se cumpla no es un error, solo decide qué regla se aplica.
            var condition = new List<ReportError>();
            Apply(rule.If, value, path, condition, 1, deadline);
            var next = condition.Count == 0 ? rule.Then : rule.Else;
            if (next is not null) { Apply(next, value, path, errors, maxErrors, deadline); }
        }
    }

    private static bool Matches(Regex pattern, string text, string path, Deadline deadline)
    {
        // En .NET, el plazo de un patrón se fija al crearlo. Si al informe le queda menos, se crea otro igual con
        // el tiempo restante. Solo ocurre al final del plazo: lo normal es reutilizar el que ya existe.
        var remaining = deadline.Remaining();
        var isShortened = remaining < pattern.MatchTimeout;
        if (isShortened) { pattern = new Regex(pattern.ToString(), pattern.Options, remaining); }

        try { return pattern.IsMatch(text); }
        // No se sabe si cumple el patrón, así que se interrumpe todo. La excepción original contiene el texto
        // analizado: se sustituye por otra que solo lleva el lugar.
        catch (RegexMatchTimeoutException) { throw isShortened ? Deadline.Expired() : new ValidationTimeoutException("pattern_timeout", path); }
    }

    private static bool HasType(JsonElement value, string type) => type switch
    {
        "object" => value.ValueKind == JsonValueKind.Object,
        "array" => value.ValueKind == JsonValueKind.Array,
        "string" => value.ValueKind == JsonValueKind.String,
        "boolean" => value.ValueKind is JsonValueKind.True or JsonValueKind.False,
        "number" => value.ValueKind == JsonValueKind.Number,
        _ => value.ValueKind == JsonValueKind.Number && JsonNumber.IsInteger(value),
    };
}
