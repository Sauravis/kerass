using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Hosting.Server;
using Microsoft.AspNetCore.Hosting.Server.Features;
using Microsoft.Extensions.DependencyInjection;
using Xunit;

namespace Kerass.IntegrationTests;

// HTTPS con el servidor web real. Los certificados son temporales y se parecen al de desarrollo: autofirmados y sin ser una autoridad.
// Ningún cliente ignora errores: el que confía lo hace en un certificado concreto.
public sealed class HttpsTests
{
    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Un_cliente_que_confia_en_el_certificado_conecta()
    {
        using var server = new Server("localhost");

        Assert.Equal("Healthy", await server.GetAsync("localhost", server.Certificate));
    }

    [Fact]
    public async Task Sin_confianza_o_con_otro_nombre_la_conexion_falla()
    {
        using var server = new Server("localhost");
        using var renamed = new Server("otro.test");
        using var other = new Server("localhost");

        Assert.Equal(SslPolicyErrors.RemoteCertificateChainErrors, await server.RejectedAsync(null));
        Assert.Equal(SslPolicyErrors.RemoteCertificateChainErrors, await server.RejectedAsync(other.Certificate));
        Assert.Equal(SslPolicyErrors.RemoteCertificateNameMismatch, await renamed.RejectedAsync(renamed.Certificate));
    }

    [Theory]
    [InlineData(SslProtocols.Tls12)]
    [InlineData(SslProtocols.Tls13)]
    public async Task Admite_TLS_1_2_y_1_3(SslProtocols version)
    {
        using var server = new Server("localhost");
        using var client = new TcpClient();
        await client.ConnectAsync(IPAddress.Loopback, server.Port, Stop);
        await using var tls = new SslStream(client.GetStream());

        await tls.AuthenticateAsClientAsync(Options(server.Certificate, version), Stop);

        Assert.Equal(version, tls.SslProtocol);
    }

    // La imagen de .NET rechaza TLS 1.0 y 1.1 aunque la API los admitiera. Esto comprueba que la API tampoco los pide.
    [Fact]
    public void La_API_solo_configura_TLS_1_2_y_1_3()
    {
        using var server = new Server("localhost");

        Assert.Equal(SslProtocols.Tls12 | SslProtocols.Tls13, server.Protocols);
    }

    // El saludo se escribe a mano: un cliente actual puede negarse a usar esas versiones, y la prueba no diría nada del servidor.
    // El mismo saludo con TLS 1.2 sí se acepta, así que lo rechazado es la versión.
    [Theory]
    [InlineData(1, false)]
    [InlineData(2, false)]
    [InlineData(3, true)]
    public async Task Rechaza_TLS_1_0_y_1_1(byte minor, bool accepted)
    {
        using var server = new Server("localhost");
        using var client = new TcpClient();
        await client.ConnectAsync(IPAddress.Loopback, server.Port, Stop);

        await client.GetStream().WriteAsync(ClientHello(minor), Stop);
        var record = new byte[7];
        await client.GetStream().ReadExactlyAsync(record, Stop);

        // Un registro empieza por su tipo, la versión y el tamaño. Tipo 22 y mensaje 2: el servidor acepta y contesta al saludo.
        // Tipo 21, gravedad 2 y motivo 70: "versión no admitida", y se corta.
        if (accepted) { Assert.Equal((22, 2), (record[0], record[5])); }
        else { Assert.Equal((21, 2, 70), (record[0], record[5], record[6])); }
    }

    [Fact]
    public async Task Hablar_HTTP_al_puerto_HTTPS_no_obtiene_respuesta()
    {
        using var server = new Server("localhost");
        using var client = new TcpClient();
        await client.ConnectAsync(IPAddress.Loopback, server.Port, Stop);

        await client.GetStream().WriteAsync(Encoding.ASCII.GetBytes("GET /health/live HTTP/1.1\r\nHost: localhost\r\n\r\n"), Stop);
        using var received = new MemoryStream();
        try { await client.GetStream().CopyToAsync(received, Stop); }
        catch (IOException) { } // Cierre brusco: también vale.

        Assert.DoesNotContain("HTTP/1.1 200", Encoding.ASCII.GetString(received.ToArray()));
    }

    [Fact]
    public void Sin_certificado_la_API_no_arranca()
    {
        using var api = new TestApi();

        var error = Assert.ThrowsAny<Exception>(() => Start(api));

        Assert.Contains("certificate", error.ToString(), StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public async Task La_clave_privada_no_aparece_en_los_registros()
    {
        using var server = new Server("localhost");
        await server.GetAsync("localhost", server.Certificate);
        var secret = File.ReadAllLines(server.KeyPath)[1];

        Assert.DoesNotContain(server.Logs, line => line.Contains(secret) || line.Contains("PRIVATE KEY"));
    }

    // El primer mensaje de TLS (RFC 5246), que ofrece como máximo la versión 1.x indicada: 1 es TLS 1.0; 2, TLS 1.1; 3, TLS 1.2.
    private static byte[] ClientHello(byte minor)
    {
        byte[] extensions =
        [
            0, 10, 0, 6, 0, 4, 0, 29, 0, 23,        // Curvas: X25519 y P-256.
            0, 11, 0, 2, 1, 0,                      // Puntos sin comprimir.
            0, 13, 0, 8, 0, 6, 4, 1, 8, 4, 2, 1,    // Firmas: RSA con SHA-256, RSA-PSS y RSA con SHA-1.
        ];
        byte[] body =
        [
            3, minor, .. RandomNumberGenerator.GetBytes(32), 0,
            0, 6, 0xC0, 0x2F, 0xC0, 0x13, 0, 0x2F,  // Cifrados: uno de TLS 1.2 y dos que también valen para TLS 1.0 y 1.1.
            1, 0,                                   // Sin compresión.
            0, (byte)extensions.Length, .. extensions,
        ];
        return [22, 3, 1, 0, (byte)(body.Length + 4), 1, 0, 0, (byte)body.Length, .. body];
    }

    // Devuelve las versiones de TLS que ha configurado la API: aquí llegan ya aplicadas, y no se cambian.
    private static SslProtocols Start(TestApi api)
    {
        var protocols = SslProtocols.None;
        api.UseKestrel(options => options.Listen(IPAddress.Loopback, 0, listen => listen.UseHttps(https => protocols = https.SslProtocols)));
        api.StartServer();
        return protocols;
    }

    private static SslClientAuthenticationOptions Options(X509Certificate2? trusted, SslProtocols version = SslProtocols.None)
    {
        var policy = new X509ChainPolicy { TrustMode = X509ChainTrustMode.CustomRootTrust, RevocationMode = X509RevocationMode.NoCheck };
        if (trusted is not null) { policy.CustomTrustStore.Add(trusted); }
        return new() { TargetHost = "localhost", EnabledSslProtocols = version, CertificateChainPolicy = policy };
    }

    private sealed class Server : IDisposable
    {
        private readonly DirectoryInfo folder = Directory.CreateTempSubdirectory("kerass");
        private readonly TestApi api;

        public Server(string name)
        {
            using var key = RSA.Create(2048);
            var request = new CertificateRequest("CN=" + name, key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
            var names = new SubjectAlternativeNameBuilder();
            names.AddDnsName(name);
            request.CertificateExtensions.Add(names.Build());
            request.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, true));
            request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension([new("1.3.6.1.5.5.7.3.1")], true));
            using var created = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddMinutes(-5), DateTimeOffset.UtcNow.AddHours(1));
            Certificate = X509CertificateLoader.LoadCertificate(created.Export(X509ContentType.Cert));

            var path = Path.Combine(folder.FullName, "prueba.pem");
            File.WriteAllText(path, created.ExportCertificatePem());
            File.WriteAllText(KeyPath, key.ExportPkcs8PrivateKeyPem());
            api = new TestApi(https: (path, KeyPath));
            Protocols = Start(api);
        }

        public SslProtocols Protocols { get; }
        public X509Certificate2 Certificate { get; }
        public string KeyPath => Path.Combine(folder.FullName, "prueba.key");
        public IEnumerable<string> Logs => api.Logs.All;
        public int Port => new Uri(api.Services.GetRequiredService<IServer>().Features.Get<IServerAddressesFeature>()!.Addresses.Single()).Port;

        public async Task<string> GetAsync(string name, X509Certificate2? trusted)
        {
            using var client = new HttpClient(new SocketsHttpHandler { SslOptions = Options(trusted), AllowAutoRedirect = false });
            return await client.GetStringAsync($"https://{name}:{Port}/health/live", Stop);
        }

        // El motivo exacto del rechazo. La conexión falla de todos modos: solo se acepta si no hay ningún error.
        public async Task<SslPolicyErrors> RejectedAsync(X509Certificate2? trusted)
        {
            var reason = SslPolicyErrors.None;
            using var client = new TcpClient();
            await client.ConnectAsync(IPAddress.Loopback, Port, Stop);
            await using var tls = new SslStream(client.GetStream());
            var options = Options(trusted);
            options.RemoteCertificateValidationCallback = (_, _, _, errors) => (reason = errors) == SslPolicyErrors.None;
            await Assert.ThrowsAsync<AuthenticationException>(() => tls.AuthenticateAsClientAsync(options, Stop));
            return reason;
        }

        public void Dispose()
        {
            api.Dispose();
            Certificate.Dispose();
            folder.Delete(recursive: true);
        }
    }
}
