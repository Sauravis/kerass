using System.Diagnostics;
using System.Net.Sockets;
using System.Text;
using Kerass.Api;
using Kerass.Core;
using Microsoft.AspNetCore.Server.Kestrel.Core;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Options;
using Xunit;
using static Kerass.IntegrationTests.KestrelTests;

namespace Kerass.IntegrationTests;

// Peticiones y conexiones anómalas contra el servidor web real.
public sealed class HostileConnectionTests
{
    private const string Secret = "SECRETO-FICTICIO-7391";

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    // Kestrel rechaza algunas antes de llegar a nuestro código: responde sin Problem Details.
    private static readonly Dictionary<string, (string Request, string Status)> Requests = new()
    {
        ["algo que no es HTTP"] = ($"{Secret}\r\n\r\n", "400"),
        ["dirección enorme"] = ($"POST /{Secret}{new string('a', 10_000)} HTTP/1.1\r\nHost: localhost\r\n\r\n", "414"),
        ["cabecera enorme"] = (Post($"X-Prueba: {Secret}{new string('a', 40_000)}\r\nContent-Length: 0"), "431"),
        ["demasiadas cabeceras"] = (Post(string.Concat(Enumerable.Range(0, 200).Select(i => $"X-{i}: {Secret}\r\n")) + "Content-Length: 0"), "431"),
        ["sin Host"] = ($"POST {ReportReception.Route}?{Secret} HTTP/1.1\r\nContent-Length: 0\r\n\r\n", "400"),
        ["Host ajeno"] = ($"POST {ReportReception.Route} HTTP/1.1\r\nHost: {Secret}.example\r\nConnection: close\r\nContent-Length: 0\r\n\r\n", "400"),
        ["tamaño negativo"] = (Post("Content-Length: -1"), "400"),
        ["tamaño que no es un número"] = (Post($"Content-Length: {Secret}"), "400"),
        ["dos tamaños distintos"] = (Post("Content-Length: 1\r\nContent-Length: 2"), "400"),
        ["sin tamaño ni trozos"] = (Post("X-Prueba: 1"), "400"),
        ["codificación de transferencia desconocida"] = (Post($"Transfer-Encoding: {Secret}"), "400"),
        ["byte nulo en una cabecera"] = (Post($"X-Prueba: {Secret}\0"), "400"),
        ["método inventado"] = ($"{"INVENTADO"} {ReportReception.Route} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n", "405"),
        ["dos tipos de contenido"] = (Post("Content-Type: text/plain\r\nContent-Length: 0"), "415"),
    };

    public static TheoryData<string> RequestNames => [.. Requests.Keys];

    [Theory]
    [MemberData(nameof(RequestNames))]
    public async Task Una_peticion_anomala_se_rechaza_y_el_servicio_sigue_bien(string name)
    {
        using var api = Start();
        var (request, status) = Requests[name];

        AssertStatus(status, await ExchangeAsync(api, request), Secret);

        AssertStatus("202", await SendValidAsync(api));
        Assert.DoesNotContain(api.Logs.All, line => line.Contains(Secret) || line.Contains("|Error|"));
    }

    // Declarar el tamaño de dos formas a la vez sirve para colar una segunda petición escondida en la primera.
    [Fact]
    public async Task Una_peticion_escondida_en_otra_no_se_atiende()
    {
        using var api = Start();
        var hidden = $"POST {ReportReception.Route} HTTP/1.1\r\nHost: localhost\r\nContent-Length: 0\r\n\r\n";

        var answer = await ExchangeAsync(api, Post("Content-Length: 5\r\nTransfer-Encoding: chunked", close: false) + "0\r\n\r\n" + hidden);

        Assert.Equal(1, answer.Split("HTTP/1.1 ").Length - 1);
        Assert.Single(api.Logs.Reports);
    }

    [Fact]
    public async Task Un_informe_en_trozos_de_un_byte_se_admite()
    {
        using var api = Start();
        var body = new StringBuilder();
        foreach (var letter in Encoding.Latin1.GetString(Samples.Bytes("examples", "report-ok"))) { body.Append("1\r\n").Append(letter).Append("\r\n"); }

        using var client = await ConnectAsync(api);
        var answer = ReadAnswerAsync(client);
        await client.GetStream().WriteAsync(Encoding.Latin1.GetBytes(Post("Transfer-Encoding: chunked") + body + "0\r\n\r\n"), Stop);

        AssertStatus("202", await answer);
    }

    // El cupo de un equipo en un minuto, del tamaño máximo y a la vez.
    [Fact]
    public async Task Sesenta_informes_de_256_KiB_a_la_vez_se_atienden()
    {
        using var api = Start();

        var answers = await Task.WhenAll(Enumerable.Range(0, 60).Select(_ => SendValidAsync(api, ReportLimits.MaxBytes)));

        Assert.All(answers, answer => AssertStatus("202", answer));
        Assert.Equal(60, api.Logs.Reports.Length);
    }

    [Fact]
    public async Task La_conexion_101_se_cierra_y_al_liberar_se_vuelve_a_atender()
    {
        using var api = Start();
        var open = new List<TcpClient>();
        for (var i = 0; i < 100; i++)
        {
            open.Add(await ConnectAsync(api));
            await WriteAsync(open[i], "Content-Length: 100\r\n\r\n");
        }

        Assert.Equal("", await ExchangeAsync(api, Post("Content-Length: 0")));

        open.ForEach(client => client.Dispose());
        var answer = "";
        for (var i = 0; i < 100 && answer.Length == 0; i++)
        {
            await Task.Delay(50, Stop);
            answer = await SendValidAsync(api);
        }
        AssertStatus("202", answer);
    }

    [Fact]
    public async Task Cincuenta_envios_lentos_reciben_408_y_se_liberan()
    {
        using var api = Start(TestApi.ManyRequests with { BodyTimeout = TimeSpan.FromSeconds(1) });

        var answers = await Task.WhenAll(Enumerable.Range(0, 50).Select(_ => ExchangeAsync(api, Post("Content-Length: 1000") + "{")));

        Assert.All(answers, answer => AssertStatus("408", answer));
        AssertStatus("202", await SendValidAsync(api));
    }

    [Fact]
    public async Task Si_el_cliente_se_va_durante_la_validacion_no_queda_ningun_error()
    {
        using var open = new ManualResetEventSlim();
        using var inside = new ManualResetEventSlim();
        using var api = Start(validate: _ => { inside.Set(); open.Wait(TimeSpan.FromSeconds(30)); return new([]); });
        using (var client = await ConnectAsync(api))
        {
            await WriteAsync(client, "Content-Length: 2\r\n\r\n{}");
            Assert.True(await Task.Run(() => inside.Wait(TimeSpan.FromSeconds(10)), Stop));
            client.LingerState = new LingerOption(true, 0);
        }
        await Task.Delay(200, Stop);
        open.Set();

        Assert.Single(await api.Logs.WaitForReportAsync());
        AssertStatus("202", await SendValidAsync(api));
        Assert.DoesNotContain(api.Logs.All, line => line.Contains("|Error|") || line.Contains("|Critical|"));
    }

    [Fact]
    public void Limites_de_conexiones_y_apagado()
    {
        using var api = Start();
        var limits = api.Services.GetRequiredService<IOptions<KestrelServerOptions>>().Value.Limits;

        Assert.Equal(100, limits.MaxConcurrentConnections);
        Assert.Equal(TimeSpan.FromSeconds(10), limits.RequestHeadersTimeout);
        Assert.Equal(TimeSpan.FromSeconds(10), limits.KeepAliveTimeout);
        Assert.Equal(TimeSpan.FromSeconds(5), api.Services.GetRequiredService<IOptions<HostOptions>>().Value.ShutdownTimeout);
    }

    internal static string Post(string headers, bool close = true) =>
        $"POST {ReportReception.Route} HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer {TestApi.Credential}\r\nContent-Type: application/json\r\n{(close ? "Connection: close\r\n" : "")}{headers}\r\n\r\n";

    internal static async Task<string> ExchangeAsync(TestApi api, string request, int maxSeconds = 20)
    {
        using var client = await ConnectAsync(api);
        var answer = ReadAnswerAsync(client, maxSeconds);
        try { await client.GetStream().WriteAsync(Encoding.ASCII.GetBytes(request), Stop); }
        catch (IOException) { } // El servidor puede cerrar antes de leerlo todo.
        try { return await answer; }
        catch (IOException) { return ""; }
    }

    private static async Task<string> SendValidAsync(TestApi api, int? size = null)
    {
        var body = size is { } bytes ? Samples.Padded(bytes) : Samples.Bytes("examples", "report-ok");
        return await ExchangeAsync(api, Post($"Content-Length: {body.Length}") + Encoding.ASCII.GetString(body));
    }

    private static void AssertStatus(string expected, string answer, string? secret = null)
    {
        Assert.StartsWith($"HTTP/1.1 {expected} ", answer);
        if (secret is not null) { Assert.DoesNotContain(secret, answer); }
    }
}

// Los plazos reales, sin acortar. Clases separadas para que xUnit las ejecute a la vez.
public sealed class RealBodyTimeoutTests
{
    [Fact]
    public async Task El_cuerpo_tiene_30_segundos_reales()
    {
        using var api = Start(new AgentLimits());
        var start = Stopwatch.GetTimestamp();

        var answer = await HostileConnectionTests.ExchangeAsync(api, HostileConnectionTests.Post("Content-Length: 100") + "{", maxSeconds: 60);

        AssertStatus("408", answer);
        Assert.InRange(Stopwatch.GetElapsedTime(start).TotalSeconds, 29, 40);
    }
}

public sealed class RealHeadersTimeoutTests
{
    [Theory]
    [InlineData("")]
    [InlineData("POST / HTTP/1.1\r\nHost: localhost\r\nX-Prueba: ")]
    public async Task Una_conexion_que_no_termina_de_pedir_se_cierra_a_los_10_segundos(string sent)
    {
        using var api = Start();
        var start = Stopwatch.GetTimestamp();

        var answer = await HostileConnectionTests.ExchangeAsync(api, sent, maxSeconds: 40);

        Assert.True(answer.Length == 0 || answer.StartsWith("HTTP/1.1 408 ", StringComparison.Ordinal), answer);
        Assert.InRange(Stopwatch.GetElapsedTime(start).TotalSeconds, 9, 20);
        Assert.Empty(api.Logs.Reports);
    }
}
