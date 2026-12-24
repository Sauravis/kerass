using System.Diagnostics;
using System.Text;
using Kerass.Core;
using Xunit;

namespace Kerass.UnitTests;

// Un informe que no se ha podido comprobar entero nunca se acepta, y el plazo agotado es un error controlado.
public sealed class TimeoutTests
{
    // El "!" final impide que cumpla el patrón, y .NET prueba todas las formas de repartir las letras entre las
    // cinco listas. Son distintas a propósito: si fueran iguales, .NET las uniría en una y sería rápido.
    private const string SlowPattern = @"^[ab]+[abc]+[ab]+[abc]+[ab]+(?![\\s\\S])";
    private static readonly string SlowText = new string('a', 3_000) + "!";
    private static readonly TimeSpan Minute = TimeSpan.FromMinutes(1);

    private static ReportValidator WithSchema(string rules) => WithSchema(rules, TimeSpan.FromMilliseconds(50), Minute, TimeProvider.System);

    private static ReportValidator WithSchema(string rules, TimeSpan patternTime, TimeSpan totalTime, TimeProvider clock) => new(ContractSchema.Parse(Encoding.UTF8.GetBytes($$"""
        {
          "$schema": "https://json-schema.org/draft/2020-12/schema",
          "properties": { "schema_version": { "const": "1.0" } },
          "allOf": [ {{rules}} ]
        }
        """), patternTime), totalTime, clock);

    private static ValidationResult Validate(ReportValidator validator, string x) =>
        validator.Validate(Encoding.UTF8.GetBytes($$"""{ "schema_version": "1.0", "x": "{{x}}", "prohibido": 1, "collected_at": "2027-01-15T09:30:00Z" }"""));

    // Cada regla prohíbe un campo que el informe lleva. Tomar el plazo agotado por "no se cumple" lo aceptaría.
    [Theory]
    [InlineData("""{ "if": { "properties": { "x": { "pattern": "PATRON" } } }, "then": { "properties": { "prohibido": false } } }""")]
    [InlineData("""{ "if": { "if": { "properties": { "x": { "pattern": "PATRON" } } }, "then": {}, "else": {} }, "then": { "properties": { "prohibido": false } } }""")]
    [InlineData("""{ "if": { "allOf": [{ "properties": { "x": { "pattern": "PATRON" } } }] }, "then": {}, "else": {} }""")]
    [InlineData("""{ "properties": { "x": { "pattern": "PATRON" } } }""")]
    public void Un_patron_que_agota_su_plazo_interrumpe_la_validacion(string rules)
    {
        var watch = Stopwatch.StartNew();

        var result = Validate(WithSchema(rules.Replace("PATRON", SlowPattern)), SlowText);

        Assert.Equal([new ReportError(ErrorKind.Timeout, "pattern_timeout", "/x")], result.Errors);
        Assert.True(watch.Elapsed < TimeSpan.FromSeconds(5));
    }

    // El reloj simulado está parado: el plazo total no se agota al consultarlo, y solo puede agotarlo el patrón.
    // Si el patrón recibiera su propio plazo, tardaría 20 segundos y el error sería "pattern_timeout".
    [Theory]
    [InlineData("""{ "if": { "properties": { "x": { "pattern": "PATRON" } } }, "then": { "properties": { "prohibido": false } } }""")]
    [InlineData("""{ "properties": { "x": { "pattern": "PATRON" } } }""")]
    public void Un_patron_no_recibe_mas_tiempo_del_que_le_queda_al_informe(string rules)
    {
        var validator = WithSchema(rules.Replace("PATRON", SlowPattern), TimeSpan.FromSeconds(20), TimeSpan.FromMilliseconds(50), new ManualClock());
        var watch = Stopwatch.StartNew();

        var result = Validate(validator, SlowText);

        Assert.Equal([new ReportError(ErrorKind.Timeout, "validation_timeout", "")], result.Errors);
        // Con mucho margen, para que un equipo ocupado no haga fallar la prueba.
        Assert.True(watch.Elapsed < TimeSpan.FromSeconds(5), $"Ha tardado {watch.Elapsed}.");
    }

    [Fact]
    public void El_tiempo_restante_disminuye_hasta_agotarse()
    {
        var clock = new ManualClock();
        var deadline = new Deadline(clock, TimeSpan.FromSeconds(2));
        Assert.Equal(TimeSpan.FromSeconds(2), deadline.Remaining());

        clock.Now = TimeSpan.FromSeconds(1.9);
        Assert.Equal(TimeSpan.FromSeconds(0.1), deadline.Remaining());

        clock.Now = TimeSpan.FromSeconds(2);
        Assert.Equal("validation_timeout", Assert.Throws<ValidationTimeoutException>(() => deadline.Remaining()).Code);
        Assert.Throws<ValidationTimeoutException>(deadline.Check);
    }

    [Fact]
    public void Una_condicion_con_patron_funciona_si_se_puede_evaluar()
    {
        var validator = WithSchema("""{ "if": { "properties": { "x": { "pattern": "^a+(?![\\s\\S])" } } }, "then": { "properties": { "prohibido": false } } }""");

        Assert.Equal("field_not_allowed", Assert.Single(Validate(validator, "aaa").Errors).Code);
        Assert.True(Validate(validator, "bbb").IsValid);
    }

    [Fact]
    public void Los_plazos_son_los_previstos()
    {
        Assert.Equal(TimeSpan.FromSeconds(2), ReportLimits.MaxValidationTime);
        Assert.Equal(TimeSpan.FromSeconds(1), ReportLimits.MaxPatternTime);
    }

    // El reloj simulado avanza un segundo en cada consulta. Así se agota el plazo en todos los puntos posibles.
    [Theory]
    [InlineData("examples", "report-problems")]
    [InlineData("invalid", "unknown-severity")]
    public void El_plazo_total_se_respeta_en_cualquier_momento(string folder, string name)
    {
        var json = Samples.Bytes(folder, name);
        var clock = new StepClock();
        var expected = new ReportValidator(ContractSchema.Load(), TimeSpan.FromDays(1), clock).Validate(json);
        var steps = clock.Steps;
        Assert.True(steps > 100, "Se consulta el plazo muy pocas veces.");

        // La primera consulta marca el comienzo: hacen falta tantos pasos como consultas haya después.
        for (var limit = 0; limit < steps; limit++)
        {
            var result = new ReportValidator(ContractSchema.Load(), TimeSpan.FromSeconds(limit), new StepClock()).Validate(json);
            Assert.Equal([new ReportError(ErrorKind.Timeout, "validation_timeout", "")], result.Errors);
        }
        Assert.Equal(expected.Errors, new ReportValidator(ContractSchema.Load(), TimeSpan.FromSeconds(steps), new StepClock()).Validate(json).Errors);
    }

    // Leer el JSON es una sola operación de .NET que no se puede interrumpir: el plazo se consulta al volver.
    // Con un JSON roto no hay más consultas que la última. Sin ella, el resultado sería "json_invalid".
    [Fact]
    public void El_plazo_se_consulta_tambien_al_terminar() =>
        Assert.Equal([new ReportError(ErrorKind.Timeout, "validation_timeout", "")],
            new ReportValidator(ContractSchema.Load(), TimeSpan.Zero, TimeProvider.System).Validate("{"u8.ToArray()).Errors);

    [Fact]
    public void El_tamano_se_rechaza_sin_gastar_plazo() =>
        Assert.Equal(ErrorKind.TooLarge, Assert.Single(new ReportValidator(ContractSchema.Load(), TimeSpan.Zero, TimeProvider.System)
            .Validate(new byte[ReportLimits.MaxBytes + 1]).Errors).Kind);

    private sealed class StepClock : TimeProvider
    {
        public long Steps { get; private set; }
        public override long TimestampFrequency => 1;
        public override long GetTimestamp() => Steps++;
    }

    private sealed class ManualClock : TimeProvider
    {
        public TimeSpan Now { get; set; }
        public override long TimestampFrequency => TimeSpan.TicksPerSecond;
        public override long GetTimestamp() => Now.Ticks;
    }
}
