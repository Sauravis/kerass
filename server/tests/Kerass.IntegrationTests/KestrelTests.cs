using System.Net;
using System.Net.Sockets;
using System.Text;
using Kerass.Api;
using Kerass.Core;
using Microsoft.AspNetCore.Hosting.Server;
using Microsoft.AspNetCore.Hosting.Server.Features;
using Microsoft.AspNetCore.Server.Kestrel.Core;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Options;
using Xunit;

namespace Kerass.IntegrationTests;

// Con el servidor web real y conexiones de verdad, dentro del contenedor de pruebas, que no tiene red.
// Las peticiones se escriben a mano para controlar cuándo llega cada byte.
public sealed class KestrelTests
{
    private static readonly AgentLimits ShortTimeout = TestApi.ManyRequests with { BodyTimeout = TimeSpan.FromMilliseconds(500) };

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    [Fact]
    public void Kestrel_tiene_el_mismo_limite_de_tamano()
    {
        using var api = Start();

        Assert.Equal(256 * 1024, api.Services.GetRequiredService<IOptions<KestrelServerOptions>>().Value.Limits.MaxRequestBodySize);
    }

    [Theory]
    [InlineData(ReportLimits.MaxBytes, "202")]
    [InlineData(ReportLimits.MaxBytes + 1, "413")]
    public async Task Limite_con_Content_Length(int size, string status)
    {
        using var api = Start();
        using var client = await ConnectAsync(api);

        await WriteAsync(client, $"Content-Length: {size}\r\n\r\n");
        // Si se anuncia demasiado, la respuesta llega sin enviar el cuerpo.
        if (status == "202") { await client.GetStream().WriteAsync(Samples.Padded(size), Stop); }

        AssertStatus(status, await ReadAnswerAsync(client));
    }

    // Kestrel cuenta también las marcas de cada trozo: por eso el caso admitido no llega justo al límite.
    [Theory]
    [InlineData(ReportLimits.MaxBytes - 1024, "202")]
    [InlineData(ReportLimits.MaxBytes + 1, "413")]
    public async Task Limite_sin_Content_Length(int size, string status)
    {
        using var api = Start();
        using var client = await ConnectAsync(api);
        var answer = ReadAnswerAsync(client);

        await WriteAsync(client, $"Transfer-Encoding: chunked\r\n\r\n{size:x}\r\n");
        await client.GetStream().WriteAsync(Samples.Padded(size), Stop);
        if (status == "202") { await WriteAsync(client, "\r\n0\r\n\r\n", first: false); }

        AssertStatus(status, await answer);
    }

    [Fact]
    public async Task Un_cuerpo_que_no_llega_responde_408_y_cierra()
    {
        using var api = Start(ShortTimeout);
        using var client = await ConnectAsync(api);

        await WriteAsync(client, "Content-Length: 100\r\n\r\n{", close: false);
        var answer = await ReadAnswerAsync(client);

        AssertStatus("408", answer);
        Assert.Contains("\"code\":\"body_timeout\"", answer);
        Assert.Contains("Connection: close", answer);
        Assert.Contains("body_timeout, 1 bytes", Assert.Single(api.Logs.Reports));
    }

    // El plazo es del cuerpo entero: enviar un byte de vez en cuando no lo alarga.
    [Fact]
    public async Task Un_goteo_de_bytes_tambien_responde_408()
    {
        using var api = Start(ShortTimeout);
        using var client = await ConnectAsync(api);
        var answer = ReadAnswerAsync(client);

        await WriteAsync(client, "Content-Length: 1000\r\n\r\n");
        try
        {
            for (var i = 0; i < 100 && !answer.IsCompleted; i++)
            {
                await client.GetStream().WriteAsync(" "u8.ToArray(), Stop);
                await Task.Delay(100, Stop);
            }
        }
        catch (IOException) { } // El servidor ya ha cerrado.

        AssertStatus("408", await answer);
    }

    // Cierre brusco: se corta la conexión. Cierre normal: el cliente termina antes de enviar lo anunciado.
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task Si_el_cliente_se_va_no_hay_408_ni_queda_nada_en_marcha(bool abrupt)
    {
        var validated = 0;
        using var api = Start(ShortTimeout, _ => { validated++; return new([]); });
        using (var client = await ConnectAsync(api))
        {
            await WriteAsync(client, "Content-Length: 100\r\n\r\n{");
            await Task.Delay(100, Stop);
            if (abrupt) { client.LingerState = new LingerOption(true, 0); }
        }

        await api.Logs.WaitForReportAsync();
        await Task.Delay(ShortTimeout.BodyTimeout * 2, Stop); // Pasado el plazo, no debe aparecer nada más.

        var line = Assert.Single(api.Logs.Reports);
        // Según el momento, Kestrel lo comunica como conexión cerrada o como cuerpo incompleto.
        Assert.Matches("resultado (client_closed|body_incomplete),", line);
        Assert.Equal(0, validated);
        Assert.DoesNotContain(api.Logs.All, entry => entry.Contains("|Error|") || entry.Contains("|Critical|"));
    }

    [Fact]
    public async Task Un_cuerpo_por_trozos_mal_formado_responde_400()
    {
        using var api = Start();
        using var client = await ConnectAsync(api);

        await WriteAsync(client, "Transfer-Encoding: chunked\r\n\r\nno-es-un-tamano\r\n");
        var answer = await ReadAnswerAsync(client);

        AssertStatus("400", answer);
        Assert.Contains("\"code\":\"body_incomplete\"", answer);
    }

    internal static TestApi Start(AgentLimits? limits = null, ValidateReport? validate = null)
    {
        var api = new TestApi(limits, validate);
        api.UseKestrel(options => options.Listen(IPAddress.Loopback, 0));
        api.StartServer();
        return api;
    }

    internal static async Task<TcpClient> ConnectAsync(TestApi api)
    {
        var address = api.Services.GetRequiredService<IServer>().Features.Get<IServerAddressesFeature>()!.Addresses.Single();
        var client = new TcpClient();
        await client.ConnectAsync(IPAddress.Loopback, new Uri(address).Port, Stop);
        return client;
    }

    internal static async Task WriteAsync(TcpClient client, string text, bool first = true, bool close = true)
    {
        var start = $"POST {ReportReception.Route} HTTP/1.1\r\nHost: localhost\r\nAuthorization: Bearer {TestApi.Credential}\r\nContent-Type: application/json\r\n" + (close ? "Connection: close\r\n" : "");
        await client.GetStream().WriteAsync(Encoding.ASCII.GetBytes(first ? start + text : text), Stop);
    }

    // Lee hasta que el servidor cierra la conexión.
    internal static async Task<string> ReadAnswerAsync(TcpClient client, int maxSeconds = 20)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(Stop);
        limit.CancelAfter(TimeSpan.FromSeconds(maxSeconds));
        var answer = new MemoryStream();
        var buffer = new byte[4096];
        try
        {
            int read;
            while ((read = await client.GetStream().ReadAsync(buffer, limit.Token)) > 0) { answer.Write(buffer, 0, read); }
        }
        catch (IOException) when (answer.Length > 0) { } // Cierre brusco después de responder.
        return Encoding.UTF8.GetString(answer.ToArray());
    }

    internal static void AssertStatus(string expected, string answer) => Assert.StartsWith($"HTTP/1.1 {expected} ", answer);
}
