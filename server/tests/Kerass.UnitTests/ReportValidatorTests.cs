using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Kerass.Core;
using Xunit;

namespace Kerass.UnitTests;

public sealed class ReportValidatorTests
{
    // La barra impide que sea un valor válido en algún campo.
    private const string Secret = "SECRETO/7f3a";
    private static readonly ReportValidator Validator = new();

    private static ValidationResult Validate(string json) => Validator.Validate(Encoding.UTF8.GetBytes(json));
    private static ValidationResult Validate(JsonNode report) => Validate(report.ToJsonString());

    private static void AssertOnly(ValidationResult result, ErrorKind kind, string code, string path) =>
        Assert.Equal([new ReportError(kind, code, path)], result.Errors);

    // --- Ejemplos de contracts/ ----------------------------------------------

    // El único error que debe producir cada ejemplo inválido.
    public static TheoryData<string, ErrorKind, string, string> InvalidReports => new()
    {
        { "missing-report-id", ErrorKind.Contract, "required_missing", "/report_id" },
        { "missing-measurement", ErrorKind.Contract, "required_missing", "/checks/0/values/free_bytes" },
        { "unsupported-major-version", ErrorKind.Version, "version_not_supported", "/schema_version" },
        { "unsupported-minor-version", ErrorKind.Version, "version_not_supported", "/schema_version" },
        { "invalid-report-id", ErrorKind.Contract, "pattern_mismatch", "/report_id" },
        { "invalid-collected-at", ErrorKind.Contract, "pattern_mismatch", "/collected_at" },
        { "unknown-root-field", ErrorKind.Contract, "unknown_field", "" },
        { "unknown-measurement", ErrorKind.Contract, "unknown_field", "/checks/0/values" },
        { "unknown-check", ErrorKind.Contract, "value_not_allowed", "/checks/0/id" },
        { "text-instead-of-number", ErrorKind.Contract, "type_mismatch", "/checks/0/values/free_bytes" },
        { "negative-number", ErrorKind.Contract, "below_minimum", "/checks/0/values/free_bytes" },
        { "target-with-path", ErrorKind.Contract, "pattern_mismatch", "/checks/0/target" },
        { "unknown-status", ErrorKind.Contract, "value_not_allowed", "/checks/1/status" },
        { "ok-without-values", ErrorKind.Contract, "required_missing", "/checks/0/values" },
        { "error-without-code", ErrorKind.Contract, "required_missing", "/checks/1/error_code" },
        { "error-with-values", ErrorKind.Contract, "field_not_allowed", "/checks/1/values" },
        { "free-text-error-code", ErrorKind.Contract, "pattern_mismatch", "/checks/1/error_code" },
        { "empty-checks", ErrorKind.Contract, "too_few_items", "/checks" },
        { "findings-not-a-list", ErrorKind.Contract, "type_mismatch", "/findings" },
        { "unknown-severity", ErrorKind.Contract, "value_not_allowed", "/findings/0/severity" },
    };

    public static TheoryData<string> ValidReports => new(Samples.Names("examples"));

    [Theory]
    [MemberData(nameof(ValidReports))]
    public void Acepta_los_ejemplos_validos(string name) => Assert.Empty(Validator.Validate(Samples.Bytes("examples", name)).Errors);

    [Theory]
    [MemberData(nameof(InvalidReports))]
    public void Rechaza_cada_ejemplo_invalido_solo_por_su_defecto(string name, ErrorKind kind, string code, string path) =>
        AssertOnly(Validator.Validate(Samples.Bytes("invalid", name)), kind, code, path);

    [Fact]
    public void Todos_los_ejemplos_invalidos_se_comprueban() =>
        Assert.Equal(Samples.Names("invalid"), InvalidReports.Select(row => row.Data.Item1).Order());

    // --- Lectura del JSON -----------------------------------------------------

    [Theory]
    [InlineData("")]
    [InlineData("   ")]
    [InlineData("{")]
    [InlineData("{\"schema_version\":\"1.0\"")]
    [InlineData("{\"schema_version\":\"1.0\",}")]
    [InlineData("{/* comentario */}")]
    [InlineData("{'schema_version':'1.0'}")]
    [InlineData("{\"a\":NaN}")]
    [InlineData("{\"a\":01}")]
    [InlineData("{} {}")]
    [InlineData("{}x")]
    [InlineData("{\"a\":1,\"a\":1}")]
    [InlineData("{\"a\":1,\"\\u0061\":1}")]                 // La misma clave, escrita de dos formas.
    [InlineData("{\"a\":{\"b\":[{\"c\":1,\"c\":2}]}}")]    // Repetida en un objeto interior.
    [InlineData("{\"a\":\"\\ud800\"}")]                     // Medio carácter, en un valor y en una clave.
    [InlineData("{\"\\ud800\":1}")]
    [InlineData("{\"\\ud800\":1,\"\\ud800\":1}")]
    public void Rechaza_un_JSON_mal_formado(string json) => AssertOnly(Validate(json), ErrorKind.Json, "json_invalid", "");

    [Fact]
    public void Rechaza_contenido_y_claves_repetidas_en_un_informe_por_lo_demas_valido()
    {
        var text = Samples.Text("examples", "report-ok").TrimEnd();

        AssertOnly(Validate(text + "{}"), ErrorKind.Json, "json_invalid", "");
        AssertOnly(Validate("{\"overall_status\":\"ok\"," + text[1..]), ErrorKind.Json, "json_invalid", "");
        Assert.True(Validate(text + " \r\n\t").IsValid);
    }

    [Fact]
    public void Rechaza_UTF8_invalido_y_BOM()
    {
        var report = Samples.Bytes("examples", "report-ok");
        var broken = report.ToArray();
        broken[report.AsSpan().IndexOf("C:"u8)] = 0xFF;

        AssertOnly(Validator.Validate(broken), ErrorKind.Json, "json_invalid", "");

        broken = report.ToArray();
        broken[report.AsSpan().IndexOf("findings"u8)] = 0xFF;   // Ahora, en el nombre de un campo.
        AssertOnly(Validator.Validate(broken), ErrorKind.Json, "json_invalid", "");

        AssertOnly(Validator.Validate(new byte[] { 0xEF, 0xBB, 0xBF }.Concat(report).ToArray()), ErrorKind.Json, "json_invalid", "");
        AssertOnly(Validator.Validate(Encoding.Unicode.GetBytes(Samples.Text("examples", "report-ok"))), ErrorKind.Json, "json_invalid", "");
    }

    [Theory]
    [InlineData("null")]
    [InlineData("[]")]
    [InlineData("\"1.0\"")]
    [InlineData("1")]
    public void Rechaza_un_JSON_que_no_es_un_objeto(string json) => AssertOnly(Validate(json), ErrorKind.Contract, "type_mismatch", "");

    // --- Versión ----------------------------------------------------------------

    [Theory]
    [InlineData("\"1.1\"")]
    [InlineData("\"2.0\"")]
    [InlineData("\"0.9\"")]
    [InlineData("\"1\"")]
    [InlineData("\"1.0.0\"")]
    [InlineData("\"1.0\\n\"")]
    [InlineData("\"\"")]
    [InlineData("1.0")]
    [InlineData("null")]
    [InlineData("[\"1.0\"]")]
    public void Rechaza_cualquier_version_distinta_de_1_0(string version)
    {
        var report = Samples.Report();
        report["schema_version"] = JsonNode.Parse(version);
        report["campo_de_otra_version"] = 1;   // No se analiza: con otra versión, el resto no se puede juzgar.

        AssertOnly(Validate(report), ErrorKind.Version, "version_not_supported", "/schema_version");
    }

    [Fact]
    public void Rechaza_un_informe_sin_version()
    {
        var report = Samples.Report();
        report.AsObject().Remove("schema_version");

        AssertOnly(Validate(report), ErrorKind.Contract, "required_missing", "/schema_version");
    }

    // --- Límites ----------------------------------------------------------------

    [Fact]
    public void Los_limites_son_los_aprobados()
    {
        Assert.Equal(262_144, ReportLimits.MaxBytes);
        Assert.Equal(200, ReportLimits.MaxChecks);
        Assert.Equal(200, ReportLimits.MaxFindings);
        Assert.Equal(8, ReportLimits.MaxDepth);
    }

    [Fact]
    public void Acepta_256_KB_exactos_y_rechaza_un_byte_mas()
    {
        var text = Samples.Text("examples", "report-ok");
        var exact = text + new string(' ', 262_144 - Encoding.UTF8.GetByteCount(text));

        Assert.True(Validate(exact).IsValid);
        AssertOnly(Validate(exact + " "), ErrorKind.TooLarge, "report_too_large", "");
    }

    [Fact]
    public void El_tamano_se_comprueba_antes_de_leer_el_JSON() =>
        AssertOnly(Validate(new string('x', 262_145)), ErrorKind.TooLarge, "report_too_large", "");

    [Theory]
    [InlineData("checks")]
    [InlineData("findings")]
    public void Acepta_200_elementos_y_rechaza_201(string list)
    {
        var report = JsonNode.Parse(Samples.Bytes("examples", "report-problems"))!;
        var items = report[list]!.AsArray();
        while (items.Count < 200) { items.Add(items[0]!.DeepClone()); }
        Assert.True(Validate(report).IsValid);

        items.Add(items[0]!.DeepClone());
        AssertOnly(Validate(report), ErrorKind.Limit, "too_many_items", "/" + list);
    }

    // Cada objeto o lista cuenta un nivel; los valores simples, no.
    [Theory]
    [InlineData("[", "]")]
    [InlineData("{\"a\":", "}")]
    public void Lee_ocho_niveles_y_rechaza_nueve(string open, string close)
    {
        string Nested(int levels) => string.Concat(Enumerable.Repeat(open, levels)) + "1" + string.Concat(Enumerable.Repeat(close, levels));

        Assert.All(Validate(Nested(8)).Errors, error => Assert.Equal(ErrorKind.Contract, error.Kind));
        AssertOnly(Validate(Nested(9)), ErrorKind.Json, "json_invalid", "");
        AssertOnly(Validate(Nested(20_000)), ErrorKind.Json, "json_invalid", "");
    }

    [Fact]
    public void La_profundidad_se_cuenta_desde_la_raiz_del_informe()
    {
        // La raíz es el nivel 1: un campo suyo con siete listas llega al 8, y con ocho, al 9.
        var text = Samples.Text("examples", "report-ok").TrimStart()[1..];

        AssertOnly(Validate("{\"extra\":[[[[[[[1]]]]]]]," + text), ErrorKind.Contract, "unknown_field", "");
        AssertOnly(Validate("{\"extra\":[[[[[[[[1]]]]]]]]," + text), ErrorKind.Json, "json_invalid", "");
    }

    [Fact]
    public void Devuelve_como_maximo_20_errores()
    {
        var report = Samples.Report();
        var broken = report["checks"]![0]!.DeepClone();
        broken["status"] = "failed";
        report["checks"] = new JsonArray([.. Enumerable.Range(0, 200).Select(_ => broken.DeepClone())]);

        Assert.Equal(20, Validate(report).Errors.Count);
    }

    // --- Campos -------------------------------------------------------------------

    [Fact]
    public void Rechaza_un_campo_desconocido_en_cualquier_objeto_sin_revelar_su_nombre()
    {
        var reviewed = 0;
        foreach (var name in Samples.Names("examples"))
        {
            var original = JsonNode.Parse(Samples.Bytes("examples", name))!;
            foreach (var path in Samples.Paths(original).Where(path => Samples.At(original, path) is JsonObject).ToList())
            {
                var report = original.DeepClone();
                Samples.At(report, path)![Secret] = 1;
                Samples.At(report, path)![Secret + "2"] = Secret;

                AssertOnly(Validate(report), ErrorKind.Contract, "unknown_field", Samples.Pointer(path));
                reviewed++;
            }
        }
        Assert.True(reviewed > 40, "Se han revisado muy pocos objetos.");
    }

    [Fact]
    public void Rechaza_una_regla_desconocida()
    {
        var report = JsonNode.Parse(Samples.Bytes("examples", "report-problems"))!;
        report["findings"]![0]!["rule"] = "disk.stolen";

        AssertOnly(Validate(report), ErrorKind.Contract, "value_not_allowed", "/findings/0/rule");
    }

    // --- Fechas ---------------------------------------------------------------------

    [Theory]
    [InlineData("2027-01-15T09:30:00Z")]
    [InlineData("2027-12-31T23:59:59Z")]
    [InlineData("2028-02-29T00:00:00Z")]
    [InlineData("2000-02-29T00:00:00Z")]
    [InlineData("0001-01-01T00:00:00Z")]    // Real, aunque absurda: valorar el reloj no corresponde aquí.
    [InlineData("9999-12-31T23:59:59Z")]
    public void Acepta_fechas_reales(string date) => Assert.Empty(WithDate(date).Errors);

    [Theory]
    [InlineData("2027-02-30T09:30:00Z")]
    [InlineData("2027-02-29T09:30:00Z")]
    [InlineData("2100-02-29T09:30:00Z")]
    [InlineData("2027-04-31T09:30:00Z")]
    [InlineData("2027-13-01T09:30:00Z")]
    [InlineData("2027-00-10T09:30:00Z")]
    [InlineData("2027-01-00T09:30:00Z")]
    [InlineData("0000-01-01T09:30:00Z")]
    [InlineData("2027-01-15T24:00:00Z")]
    [InlineData("2027-01-15T09:60:00Z")]
    [InlineData("2027-01-15T09:30:60Z")]
    public void Rechaza_fechas_imposibles_con_buena_forma(string date) =>
        AssertOnly(WithDate(date), ErrorKind.Semantic, "date_not_real", "/collected_at");

    [Theory]
    [InlineData("2027-01-15")]
    [InlineData("2027-01-15T09:30:00")]
    [InlineData("2027-01-15T09:30:00+01:00")]
    [InlineData("2027-01-15T09:30:00.5Z")]
    [InlineData("2027-01-15t09:30:00z")]
    [InlineData(" 2027-01-15T09:30:00Z")]
    [InlineData("2027-01-15T09:30:00Z\n")]
    [InlineData("٢٠٢٧-01-15T09:30:00Z")]
    public void Rechaza_fechas_con_otra_forma(string date) =>
        AssertOnly(WithDate(date), ErrorKind.Contract, "pattern_mismatch", "/collected_at");

    [Theory]
    [InlineData("es-ES")]
    [InlineData("ar-SA")]   // Usa otro calendario.
    [InlineData("tr-TR")]   // Trata de otra forma la letra i.
    [InlineData("th-TH")]
    public void El_resultado_no_depende_del_idioma_del_servidor(string culture)
    {
        var previous = CultureInfo.CurrentCulture;
        CultureInfo.CurrentCulture = new CultureInfo(culture);
        try
        {
            Assert.True(new ReportValidator().Validate(Samples.Bytes("examples", "report-problems")).IsValid);
            Assert.False(WithDate("2027-02-30T09:30:00Z").IsValid);
        }
        finally { CultureInfo.CurrentCulture = previous; }
    }

    private static ValidationResult WithDate(string date)
    {
        var report = Samples.Report();
        report["collected_at"] = date;
        return Validate(report);
    }

    // --- Números ----------------------------------------------------------------------

    [Theory]
    [InlineData("0", null)]
    [InlineData("-0", null)]
    [InlineData("-0.0e5", null)]
    [InlineData("100.5", null)]
    [InlineData("1e3", null)]
    [InlineData("9223372036854775807", null)]
    [InlineData("9223372036854775808", "number_out_of_range")]
    [InlineData("1e400", "number_out_of_range")]
    [InlineData("1e99999999999999999999999999999999999999", "number_out_of_range")]
    [InlineData("-1", "below_minimum")]
    [InlineData("-0.1", "below_minimum")]
    [InlineData("-1e-60", "below_minimum")]
    [InlineData("-1e400", "below_minimum")]
    [InlineData("\"5\"", "type_mismatch")]
    [InlineData("true", "type_mismatch")]
    [InlineData("null", "type_mismatch")]
    public void Comprueba_una_medicion(string number, string? code) => AssertNumber("max_percent", "/checks/1/values/max_percent", number, code);

    [Theory]
    [InlineData("19045", null)]
    [InlineData("19045.0", null)]           // Para JSON Schema es un entero.
    [InlineData("1.9045e4", null)]
    [InlineData("190450e-1", null)]
    [InlineData("19045.5", "type_mismatch")]
    [InlineData("1e-1", "type_mismatch")]
    [InlineData("1e-99999999999999999999999999999999999999", "type_mismatch")]
    [InlineData("19045.0000000000000000000000000000000000001", "type_mismatch")]
    [InlineData("9223372036854775808", "number_out_of_range")]
    [InlineData("-1", "below_minimum")]
    public void Comprueba_un_entero(string number, string? code) => AssertNumber("os_build", "/system/os_build", number, code);

    private static void AssertNumber(string field, string path, string number, string? code)
    {
        // Se cambia el texto y no el árbol: así el número llega escrito exactamente así.
        var text = Samples.Report().ToJsonString();
        var start = text.IndexOf($"\"{field}\":", StringComparison.Ordinal) + field.Length + 3;
        var end = text.IndexOfAny([',', '}'], start);
        var result = Validate(text[..start] + number + text[end..]);

        if (code is null) { Assert.Empty(result.Errors); return; }
        AssertOnly(result, code == "number_out_of_range" ? ErrorKind.Semantic : ErrorKind.Contract, code, path);
    }

    // --- Cadenas ------------------------------------------------------------------------

    [Fact]
    public void Comprueba_el_texto_de_target()
    {
        foreach (var valid in new[] { "C:", "a", new string('a', 80), "MSSQL$SQLEXPRESS", "Servicio de prueba" })
        {
            Assert.Empty(WithTarget(valid).Errors);
        }
        foreach (var invalid in new[] { "", new string('a', 81), "C:\n", "C:\0", "C:\\carpeta", "a/b", "ñ", "\u212A", "\u0130", "😀" })
        {
            AssertOnly(WithTarget(invalid), ErrorKind.Contract, "pattern_mismatch", "/checks/0/target");
        }

        static ValidationResult WithTarget(string target)
        {
            var report = Samples.Report();
            report["checks"]![0]!["target"] = target;
            return Validate(report);
        }
    }

    [Theory]
    [InlineData("AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")]    // Mayúsculas: el agente siempre escribe minúsculas.
    [InlineData("aaaaaaaa-aaaa-1aaa-8aaa-aaaaaaaaaaaa")]    // No es de versión 4.
    [InlineData("{aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa}")]
    [InlineData("aaaaaaaaaaaa4aaa8aaaaaaaaaaaaaaa")]
    [InlineData("")]
    public void Rechaza_un_report_id_con_otra_forma(string id)
    {
        var report = Samples.Report();
        report["report_id"] = id;

        AssertOnly(Validate(report), ErrorKind.Contract, "pattern_mismatch", "/report_id");
    }

    // --- Privacidad y robustez ------------------------------------------------------------

    [Fact]
    public void Ningun_error_contiene_datos_del_informe()
    {
        var original = Samples.Report();
        var inputs = new List<string>();
        foreach (var path in Samples.Paths(original).Where(path => path.Length > 0))
        {
            var report = original.DeepClone();
            Samples.Replace(report, path, Secret);
            inputs.Add(report.ToJsonString());

            report = original.DeepClone();
            Samples.Replace(report, path, new JsonObject { [Secret] = Secret });
            inputs.Add(report.ToJsonString());
        }
        inputs.Add($"{{\"{Secret}\":{Secret}}}");
        inputs.Add($"{{\"{Secret}\":1,\"{Secret}\":2}}");
        inputs.Add($"{Secret}");
        inputs.Add($"{{\"a\":\"{Secret}\\ud800\"}}");
        inputs.Add(Secret + new string('x', ReportLimits.MaxBytes));

        foreach (var input in inputs)
        {
            var result = Validate(input);

            Assert.NotEmpty(result.Errors);
            Assert.DoesNotContain(Secret, JsonSerializer.Serialize(result) + string.Concat(result.Errors));
            // Una ruta solo puede llevar nombres del contrato y posiciones; un código, minúsculas y guiones bajos.
            Assert.All(result.Errors, error =>
            {
                Assert.Matches(@"\A(/[a-z_0-9]+)*\z", error.Path);
                Assert.Matches(@"\A[a-z_]+\z", error.Code);
            });
        }
    }

    [Fact]
    public void Nunca_lanza_una_excepcion_con_datos_danados()
    {
        var random = new Random(20261224);   // Semilla fija: siempre son los mismos daños.
        var files = Samples.Names("examples").Select(name => Samples.Bytes("examples", name)).ToArray();
        for (var i = 0; i < 20_000; i++)
        {
            var bytes = files[i % files.Length].ToArray();
            for (var changes = random.Next(1, 4); changes > 0; changes--) { bytes[random.Next(bytes.Length)] = (byte)random.Next(256); }
            if (i % 5 == 0) { bytes = bytes[..random.Next(bytes.Length)]; }

            Assert.NotNull(Validator.Validate(bytes));
        }
    }

    [Fact]
    public void Una_sola_instancia_sirve_para_varios_hilos()
    {
        var valid = Samples.Bytes("examples", "report-ok");
        var invalid = Samples.Bytes("invalid", "unknown-severity");

        Parallel.For(0, 500, _ =>
        {
            Assert.True(Validator.Validate(valid).IsValid);
            Assert.Single(Validator.Validate(invalid).Errors);
        });
    }
}
