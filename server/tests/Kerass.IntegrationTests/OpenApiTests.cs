using System.Net;
using System.Reflection;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Kerass.Api;
using Kerass.Core;
using Kerass.Storage;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Routing;
using Microsoft.Extensions.DependencyInjection;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;

namespace Kerass.IntegrationTests;

// contracts/openapi.json se escribe a mano (D-52). Estas pruebas provocan cada respuesta en la API real y la comparan con él.
public sealed class OpenApiTests
{
    private const string Enroll = "/api/v1/agent/enroll";
    private const string Reports = "/api/v1/agent/reports";
    private const string NoDatabase = "Host=127.0.0.1;Port=1;Database=kerass;Username=ficticia;Password=ficticia;Timeout=2";

    private static readonly JsonNode Document = JsonNode.Parse(Samples.Bytes(".", "openapi"))!;

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    // Cada respuesta documentada: cómo se provoca. La clave es "ruta estado código".
    private static readonly Dictionary<string, Func<Task<Reply>>> Cases = new()
    {
        [$"{Reports} 202 accepted"] = async () => { using var api = Real(); return await SendAsync(api, await NewAgentAsync()); },
        [$"{Reports} 202 duplicate"] = async () => { using var api = Real(); var agent = await NewAgentAsync(); await SendAsync(api, agent); return await SendAsync(api, agent); },
        [$"{Reports} 400 body_incomplete"] = () => WithoutDatabaseAsync(before: Body(new IncompleteBody())),
        [$"{Reports} 400 json_invalid"] = () => WithoutDatabaseAsync("{"),
        [$"{Reports} 401 unauthorized"] = async () => { using var api = Real(); return await PostAsync(api, Reports, "{}", TestApi.Credential); },
        [$"{Reports} 403 installation_mismatch"] = async () => { using var api = Real(); var (agent, other) = (await NewAgentAsync(), await NewAgentAsync()); return await PostAsync(api, Reports, Encoding.UTF8.GetString(other.Report()), agent.Credential.Reveal()); },
        [$"{Reports} 408 body_timeout"] = () => WithoutDatabaseAsync(limits: Hurried, before: Body(new EndlessBody())),
        [$"{Reports} 409 report_conflict"] = async () => { using var api = Real(); var agent = await NewAgentAsync(); await SendAsync(api, agent); return await PostAsync(api, Reports, Encoding.UTF8.GetString(agent.Report()) + " ", agent.Credential.Reveal()); },
        [$"{Reports} 413 report_too_large"] = () => WithoutDatabaseAsync(new string(' ', ReportLimits.MaxBytes + 1)),
        [$"{Reports} 415 unsupported_media_type"] = () => WithoutDatabaseAsync(contentType: "text/plain"),
        [$"{Reports} 422 version_not_supported"] = () => WithoutDatabaseAsync(Sample("invalid", "unsupported-major-version")),
        [$"{Reports} 422 too_many_items"] = () => WithoutDatabaseAsync(TooManyChecks()),
        [$"{Reports} 422 report_invalid"] = () => WithoutDatabaseAsync(Sample("invalid", "unknown-root-field")),
        [$"{Reports} 429 too_many_requests"] = async () => { using var api = new TestApi(TestApi.ManyRequests with { ReportsPerWindow = 1 }); await PostAsync(api, Reports, "{}", TestApi.Credential); return await PostAsync(api, Reports, "{}", TestApi.Credential); },
        [$"{Reports} 500 internal_error"] = () => WithoutDatabaseAsync(validate: _ => throw new InvalidOperationException()),
        [$"{Reports} 503 database_unavailable"] = async () => { using var api = new TestApi(database: NoDatabase); return await PostAsync(api, Reports, "{}", TestApi.Credential); },
        [$"{Reports} 503 validation_timeout"] = () => WithoutDatabaseAsync(validate: _ => new([new(ErrorKind.Timeout, "pattern_timeout", "/checks/0/target")])),
        [$"{Reports} 503 service_busy"] = () => WithoutDatabaseAsync(limits: TestApi.ManyRequests with { ParallelValidations = 0, ValidationWait = TimeSpan.Zero }),

        // El cuerpo es el ejemplo del propio documento.
        [$"{Enroll} 201"] = async () => { using var api = Real(); return await PostAsync(api, Enroll, Example(), await NewCodeTextAsync(await NewDeviceAsync())); },
        [$"{Enroll} 400 body_incomplete"] = () => WithoutDatabaseAsync(route: Enroll, before: Body(new IncompleteBody())),
        [$"{Enroll} 400 json_invalid"] = () => WithoutDatabaseAsync("{", route: Enroll),
        [$"{Enroll} 401 unauthorized"] = async () => { using var api = Real(); return await PostAsync(api, Enroll, Example(), Secret.NewEnrollmentCode().Reveal()); },
        [$"{Enroll} 408 body_timeout"] = () => WithoutDatabaseAsync(route: Enroll, limits: Hurried, before: Body(new EndlessBody())),
        [$"{Enroll} 409 installation_in_use"] = async () =>
        {
            using var api = Real();
            var agent = await NewAgentAsync();
            return await PostAsync(api, Enroll, $$"""{"installation_id":"{{agent.Installation}}"}""", await NewCodeTextAsync(await NewDeviceAsync(agent.Device.OrganizationId)));
        },
        [$"{Enroll} 413 enrollment_too_large"] = () => WithoutDatabaseAsync(new string(' ', Enrollment.MaxBytes + 1), route: Enroll),
        [$"{Enroll} 415 unsupported_media_type"] = () => WithoutDatabaseAsync(route: Enroll, contentType: "text/plain"),
        [$"{Enroll} 422 enrollment_invalid"] = () => WithoutDatabaseAsync("{}", route: Enroll),
        [$"{Enroll} 429 too_many_requests"] = async () => { using var api = new TestApi(TestApi.ManyRequests with { EnrollmentsPerWindow = 1 }); await PostAsync(api, Enroll, "{}", "x"); return await PostAsync(api, Enroll, "{}", "x"); },
        // Sin configurar la base, la operación falla por algo que no es la base: un defecto.
        [$"{Enroll} 500 internal_error"] = () => WithoutDatabaseAsync(Example(), route: Enroll),
        [$"{Enroll} 503 database_unavailable"] = async () => { using var api = new TestApi(database: NoDatabase); return await PostAsync(api, Enroll, Example(), Secret.NewEnrollmentCode().Reveal()); },

        ["/health/live 200 Healthy"] = async () => { using var api = new TestApi(database: NoDatabase); return await GetAsync(api, "/health/live"); },
        ["/health/ready 200 Healthy"] = async () => { using var api = Real(); return await GetAsync(api, "/health/ready"); },
        ["/health/ready 503 Unhealthy"] = async () => { using var api = new TestApi(database: NoDatabase); return await GetAsync(api, "/health/ready"); },
    };

    public static TheoryData<string> Documented => [.. DocumentedAnswers()];

    [Fact]
    public async Task Las_rutas_y_los_metodos_son_los_de_la_API_y_el_documento_no_se_publica()
    {
        using var api = new TestApi();
        using var client = api.NewClient();
        var real = api.Services.GetRequiredService<EndpointDataSource>().Endpoints.OfType<RouteEndpoint>()
            .SelectMany(route => route.Metadata.GetMetadata<HttpMethodMetadata>()!.HttpMethods.Select(method => $"{method} {route.RoutePattern.RawText}"));

        Assert.Equal(real.Order(), Document["paths"]!.AsObject().SelectMany(path => path.Value!.AsObject().Select(method => $"{method.Key.ToUpperInvariant()} {path.Key}")).Order());
        foreach (var address in new[] { "/openapi.json", "/openapi/v1.json", "/swagger", "/contracts/openapi.json" })
        {
            using var answer = await client.GetAsync(address, Stop);
            Assert.Equal(HttpStatusCode.NotFound, answer.StatusCode);
        }
    }

    [Fact]
    public void Los_19_errores_son_los_de_la_API()
    {
        var real = typeof(HttpError).GetFields(BindingFlags.Public | BindingFlags.Static).Select(field => field.GetValue(null)).OfType<HttpError>().Select(error => $"{error.Status} {error.Code}").ToList();

        Assert.Equal(19, real.Count);
        Assert.Equal(real.Order(), DocumentedAnswers().Where(answer => answer.StartsWith("/api/", StringComparison.Ordinal))
            .Select(answer => answer[(answer.IndexOf(' ') + 1)..]).Where(answer => answer[0] >= '4').Distinct().Order());
    }

    // Una respuesta nueva en el documento sin su caso, o al revés, hace fallar esta prueba.
    [Fact]
    public void Cada_respuesta_documentada_tiene_su_caso() => Assert.Equal(Cases.Keys.Order(), DocumentedAnswers().Order());

    [Theory]
    [MemberData(nameof(Documented))]
    public async Task La_respuesta_real_es_la_documentada(string name)
    {
        var parts = name.Split(' ');
        var documented = Operation(parts[0])["responses"]![parts[1]]!;

        var reply = await Cases[name]();

        Assert.Equal(parts[1], $"{(int)reply.Status}");
        var (mediaType, content) = Assert.Single(documented["content"]!.AsObject());
        Assert.Equal(mediaType, reply.MediaType);
        AssertMatches(content!["schema"]!, mediaType == "text/plain" ? JsonValue.Create(reply.Body) : JsonNode.Parse(reply.Body), name);
        if (parts.Length == 3) { Assert.Contains(parts[2], reply.Body); }

        // Las cabeceras que importan al agente: ni falta ni sobra ninguna.
        var headers = documented["headers"]?.AsObject().ToDictionary(header => header.Key, header => $"{Resolve(header.Value!)["schema"]!["const"]}") ?? [];
        Assert.Equal(headers.OrderBy(header => header.Key), reply.Headers.OrderBy(header => header.Key));
    }

    [Theory]
    [InlineData(Enroll, "enrollmentCode")]
    [InlineData(Reports, "agentCredential")]
    [InlineData("/health/live", null)]
    [InlineData("/health/ready", null)]
    public void Solo_la_salud_se_consulta_sin_identificarse(string route, string? scheme)
    {
        Assert.Equal(scheme is null ? [] : [scheme], Operation(route)["security"]!.AsArray().SelectMany(item => item!.AsObject()).Select(item => item.Key));
        if (scheme is not null) { Assert.Equal("http bearer", $"{Document["components"]!["securitySchemes"]![scheme]!["type"]} {Document["components"]!["securitySchemes"]![scheme]!["scheme"]}"); }
    }

    // El informe no se describe dos veces: se remite al contrato que aplica Kerass.Core.
    [Fact]
    public void Las_referencias_existen_y_el_informe_remite_a_su_contrato()
    {
        var references = References(Document).ToList();

        Assert.Equal("report.schema.json", $"{Operation(Reports)["requestBody"]!["content"]!["application/json"]!["schema"]!["$ref"]}");
        Assert.Equal("urn:kerass:report:1.0", $"{JsonNode.Parse(Samples.Bytes(".", "report.schema"))!["$id"]}");
        Assert.All(references.Where(reference => reference != "report.schema.json"), reference => Assert.NotNull(At(reference)));
    }

    // --- El documento ---

    private static JsonNode Operation(string route) => Assert.Single(Document["paths"]![route]!.AsObject()).Value!;

    // "ruta estado código", con un elemento por cada código propio, estado o texto que se puede recibir.
    private static IEnumerable<string> DocumentedAnswers() =>
        from path in Document["paths"]!.AsObject()
        from answer in Operation(path.Key)["responses"]!.AsObject()
        let schema = Resolve(Assert.Single(answer.Value!["content"]!.AsObject()).Value!["schema"]!)
        let values = schema["const"] is { } text ? [$"{text}"]
            : (schema["allOf"]?[1]!["properties"]!["code"]!["enum"] ?? schema["properties"]?["status"]?["enum"])?.AsArray().Select(value => $"{value}").ToArray() ?? [""]
        from value in values
        select $"{path.Key} {answer.Key} {value}".TrimEnd();

    private static JsonNode Resolve(JsonNode node) => node["$ref"] is { } reference ? At($"{reference}")! : node;

    private static JsonNode? At(string reference) => reference.StartsWith("#/", StringComparison.Ordinal)
        ? reference[2..].Split('/').Aggregate((JsonNode?)Document, (node, step) => node?[step]) : null;

    private static IEnumerable<string> References(JsonNode? node) => node switch
    {
        JsonObject item => item.SelectMany(child => child.Key == "$ref" ? [$"{child.Value}"] : References(child.Value)),
        JsonArray list => list.SelectMany(References),
        _ => [],
    };

    // Solo las palabras que usa el documento. Cualquier otra falla: no se da por buena una regla que no se comprueba.
    private static void AssertMatches(JsonNode schema, JsonNode? value, string place)
    {
        foreach (var (word, rule) in Resolve(schema).AsObject())
        {
            switch (word)
            {
                case "description": break;
                case "type": Assert.True($"{rule}" == Type(value), $"{place}: se esperaba {rule}."); break;
                case "const": Assert.True(JsonNode.DeepEquals(rule, value), $"{place}: no es el valor fijo."); break;
                case "enum": Assert.Contains(rule!.AsArray(), item => JsonNode.DeepEquals(item, value)); break;
                case "pattern": Assert.Matches(new Regex($"{rule}"), $"{value}"); break;
                case "maxItems": Assert.True(value!.AsArray().Count <= (int)rule!, $"{place}: demasiados elementos."); break;
                case "items": foreach (var item in value!.AsArray()) { AssertMatches(rule!, item, place + "/*"); } break;
                case "allOf": foreach (var part in rule!.AsArray()) { AssertMatches(part!, value, place); } break;
                case "required": Assert.All(rule!.AsArray(), name => Assert.True(value!.AsObject().ContainsKey($"{name}"), $"{place}: falta {name}.")); break;
                case "additionalProperties": Assert.False((bool)rule!); break;
                case "properties":
                    foreach (var (name, child) in value!.AsObject())
                    {
                        // Un campo que el documento no menciona es una diferencia, salvo en la parte que solo precisa el código.
                        if (rule![name] is { } known) { AssertMatches(known, child, $"{place}/{name}"); }
                        else { Assert.True(Resolve(schema)["type"] is null, $"{place}: {name} no está documentado."); }
                    }
                    break;
                default: Assert.Fail($"La prueba no sabe comprobar '{word}'."); break;
            }
        }
    }

    private static string Type(JsonNode? value) => value?.GetValueKind() switch
    {
        JsonValueKind.Object => "object",
        JsonValueKind.Array => "array",
        JsonValueKind.String => "string",
        JsonValueKind.Number => "integer",
        _ => "otro",
    };

    // --- La API ---

    private sealed record Reply(HttpStatusCode Status, string? MediaType, string Body, Dictionary<string, string> Headers);

    private static readonly AgentLimits Hurried = TestApi.ManyRequests with { BodyTimeout = TimeSpan.FromMilliseconds(200) };

    private static TestApi Real() => new(database: ApiConnection);

    private static string Example() => Operation(Enroll)["requestBody"]!["content"]!["application/json"]!["example"]!.ToJsonString();

    private static string Sample(string folder, string name) => Encoding.UTF8.GetString(Samples.Bytes(folder, name));

    private static string TooManyChecks()
    {
        var report = JsonNode.Parse(Sample("examples", "report-ok"))!;
        var check = report["checks"]![0]!;
        report["checks"] = new JsonArray([.. Enumerable.Range(0, ReportLimits.MaxChecks + 1).Select(_ => check.DeepClone())]);
        return report.ToJsonString();
    }

    private static async Task<string> NewCodeTextAsync(DeviceIdentity device) =>
        (await new DeviceAdministration(AsAdmin).IssueCodeAsync(device.OrganizationId, device.DeviceId, Stop)).Code.Reveal();

    private static async Task<Reply> WithoutDatabaseAsync(string body = "{}", string route = Reports, string contentType = "application/json", AgentLimits? limits = null, ValidateReport? validate = null, Action<IApplicationBuilder>? before = null)
    {
        using var api = new TestApi(limits, validate, before);
        return await PostAsync(api, route, body, route == Enroll ? Secret.NewEnrollmentCode().Reveal() : TestApi.Credential, contentType);
    }

    private static Task<Reply> SendAsync(TestApi api, Agent agent) => PostAsync(api, Reports, Encoding.UTF8.GetString(agent.Report()), agent.Credential.Reveal());

    private static Task<Reply> PostAsync(TestApi api, string route, string body, string secret, string contentType = "application/json") =>
        AskAsync(api, new(HttpMethod.Post, route) { Content = TestApi.Json(Encoding.UTF8.GetBytes(body), contentType), Headers = { Authorization = new("Bearer", secret) } });

    private static Task<Reply> GetAsync(TestApi api, string route) => AskAsync(api, new(HttpMethod.Get, route));

    private static async Task<Reply> AskAsync(TestApi api, HttpRequestMessage request)
    {
        using var client = api.NewClient();
        using var sent = request;
        using var answer = await client.SendAsync(request, Stop);
        // Las de salud llevan además las suyas contra la caché, que no son para el agente.
        var watched = request.Method == HttpMethod.Post ? new[] { "Retry-After", "WWW-Authenticate", "Cache-Control" } : ["Retry-After", "WWW-Authenticate"];
        return new(answer.StatusCode, answer.Content.Headers.ContentType?.MediaType, await answer.Content.ReadAsStringAsync(Stop),
            answer.Headers.Where(header => watched.Contains(header.Key)).ToDictionary(header => header.Key, header => string.Join(", ", header.Value)));
    }

    private static Action<IApplicationBuilder> Body(Stream body) => app => app.Use((context, next) =>
    {
        context.Request.Body = body;
        return next(context);
    });

    // Lo que hace Kestrel si el cuerpo termina antes de lo anunciado. KestrelTests lo comprueba con conexiones reales.
    private sealed class IncompleteBody : MemoryStream
    {
        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) => throw new BadHttpRequestException("ficticio");
    }

    private sealed class EndlessBody : MemoryStream
    {
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            await Task.Delay(Timeout.Infinite, cancellationToken);
            return 0;
        }
    }
}
