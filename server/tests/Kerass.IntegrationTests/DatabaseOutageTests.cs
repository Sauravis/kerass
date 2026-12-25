using System.Net;
using System.Net.Sockets;
using System.Text;
using Kerass.Api;
using Kerass.Storage;
using Npgsql;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;
using static Kerass.IntegrationTests.TestIncidents;

namespace Kerass.IntegrationTests;

// La API real cuando PostgreSQL se para, se congela, se bloquea o pierde una respuesta (entrega 6, D-52).
// La base es la desechable de siempre: lo que falla es un intermediario por el que pasa solo la API de cada prueba.
public sealed class DatabaseOutageTests
{
    // Margen amplio: solo evita que una prueba se quede esperando para siempre.
    private static readonly TimeSpan Patience = TimeSpan.FromSeconds(60);

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Con_la_base_parada_responde_503_y_al_volver_guarda_todo_sin_reiniciar()
    {
        await using var relay = new DatabaseRelay();
        using var api = NewApi(relay);
        var agent = await NewAgentAsync();
        var reports = Enumerable.Range(1, 3).Select(minutes => Report(agent, -minutes)).ToArray();
        var newcomer = await NewDeviceAsync();
        var code = (await new DeviceAdministration(AsAdmin).IssueCodeAsync(newcomer.OrganizationId, newcomer.DeviceId, Stop)).Code.Reveal();
        AssertSaved(await SendAsync(api, agent, Report(agent, -10)), "accepted");

        relay.Stop();
        foreach (var report in reports) { AssertUnavailable(await SendAsync(api, agent, report)); }
        AssertUnavailable(await EnrollAsync(api, code));
        await AssertHealthAsync(api, HttpStatusCode.ServiceUnavailable);
        Assert.Equal(1L, await CountAsync(agent));

        relay.Start();
        foreach (var report in reports) { AssertSaved(await SendUntilSavedAsync(api, agent, report), "accepted"); }
        foreach (var report in reports) { AssertSaved(await SendAsync(api, agent, report), "duplicate"); }
        // El código no se gastó con la base parada.
        Assert.Equal(HttpStatusCode.Created, (await EnrollAsync(api, code)).Status);
        await AssertHealthAsync(api, HttpStatusCode.OK);
        Assert.Equal(4L, await CountAsync(agent));
        AssertCleanLogs(api);
    }

    // El contenedor detenido pierde también su nombre en la red de Docker.
    [Fact]
    public async Task Si_el_nombre_de_la_base_no_existe_responde_503()
    {
        using var api = new TestApi(database: Connect("kerass_api", "prueba-api", host: "base-parada.invalid") + ";Timeout=2");

        AssertUnavailable(await SendAsync(api, await NewAgentAsync()));
        await AssertHealthAsync(api, HttpStatusCode.ServiceUnavailable);
        AssertCleanLogs(api);
    }

    [Fact]
    public async Task Con_la_base_congelada_responde_503_y_se_recupera()
    {
        await using var relay = new DatabaseRelay();
        using var api = NewApi(relay);
        var agent = await NewAgentAsync();
        AssertSaved(await SendAsync(api, agent, Report(agent, -10)), "accepted");
        var report = Report(agent, -5);

        relay.Freeze();
        AssertUnavailable(await SendAsync(api, agent, report));
        await AssertHealthAsync(api, HttpStatusCode.ServiceUnavailable);

        relay.Thaw();
        AssertSaved(await SendUntilSavedAsync(api, agent, report), "accepted");
        await AssertHealthAsync(api, HttpStatusCode.OK);
        Assert.Equal(2L, await CountAsync(agent));
        AssertCleanLogs(api);
    }

    // La orden de guardar, o la de confirmar, no llega hasta que la API ya ha renunciado. Guardada o no, queda una sola vez.
    [Theory]
    [InlineData("INSERT INTO reports")]
    [InlineData("COMMIT")]
    public async Task Si_se_congela_a_mitad_del_guardado_el_reenvio_no_duplica(string order)
    {
        await using var relay = new DatabaseRelay();
        using var api = NewApi(relay);
        var agent = await NewAgentAsync();
        var report = Report(agent, -5, free: 2);

        relay.FreezeOn(order);
        AssertUnavailable(await SendAsync(api, agent, report));
        Assert.True(relay.Triggered);
        Assert.Equal(0L, await CountAsync(agent));

        relay.Thaw();
        Assert.Equal(HttpStatusCode.Accepted, (await SendUntilSavedAsync(api, agent, report)).Status);
        AssertSaved(await SendAsync(api, agent, report), "duplicate");
        Assert.Equal(1L, await CountAsync(agent));
        // Ni el informe ni la incidencia que abre se repiten.
        Assert.Equal("critical open 0", await IncidentsAsync(agent));
        AssertCleanLogs(api);
    }

    [Fact]
    public async Task Si_se_pierde_la_respuesta_despues_de_guardar_el_reenvio_no_duplica()
    {
        await using var relay = new DatabaseRelay();
        using var api = NewApi(relay);
        var agent = await NewAgentAsync();
        var report = Report(agent, -5, free: 2);

        relay.LoseCommitAnswer();
        AssertUnavailable(await SendAsync(api, agent, report));
        Assert.True(relay.Triggered);
        // Está guardado, aunque la API no lo sepa.
        Assert.Equal(1L, await CountAsync(agent));

        AssertSaved(await SendUntilSavedAsync(api, agent, report), "duplicate");
        Assert.Equal(1L, await CountAsync(agent));
        Assert.Equal("critical open 0", await IncidentsAsync(agent));
        AssertCleanLogs(api);
    }

    // PostgreSQL funciona, pero otra operación retiene la ficha del equipo más de lo que se espera. Hay dos plazos: el de la API,
    // que aquí se indica, y el de PostgreSQL para su cuenta, siempre 5 segundos. En compose.yaml coinciden y puede vencer cualquiera.
    // Con 2 segundos corta la API; con 15, PostgreSQL, que cancela la orden con el error 57014.
    [Theory]
    [InlineData(2)]
    [InlineData(5)]
    [InlineData(15)]
    public async Task Con_la_ficha_bloqueada_responde_503_sin_afectar_a_otros_equipos(int seconds)
    {
        await using var relay = new DatabaseRelay();
        using var api = NewApi(relay, seconds);
        var (agent, other) = (await NewAgentAsync(), await NewAgentAsync());
        var report = Report(agent, -5);
        await using (var limit = AsApi.CreateCommand("SHOW statement_timeout")) { Assert.Equal("5s", await limit.ExecuteScalarAsync(Stop)); }

        await using (var holder = await AsAdmin.OpenConnectionAsync(Stop))
        await using (var transaction = await holder.BeginTransactionAsync(Stop))
        {
            await using var hold = new NpgsqlCommand($"SELECT set_config('kerass.organization_id', '{agent.Device.OrganizationId}', true); SELECT 1 FROM devices FOR UPDATE", holder);
            await hold.ExecuteNonQueryAsync(Stop);
            AssertUnavailable(await SendAsync(api, agent, report));
            AssertSaved(await SendAsync(api, other), "accepted");
        }

        AssertSaved(await SendUntilSavedAsync(api, agent, report), "accepted");
        Assert.Equal(1L, await CountAsync(agent));
        AssertCleanLogs(api);
    }

    // Un 503 invita a repetir. Un dato que la base rechaza o un permiso que falta son defectos, y no deben pasar por una caída.
    [Theory]
    [InlineData(PostgresErrorCodes.CheckViolation)]
    [InlineData(PostgresErrorCodes.InsufficientPrivilege)]
    public async Task Otro_error_de_la_base_sigue_siendo_un_500(string state)
    {
        using var api = new TestApi(save: (_, _, _, _) => throw new PostgresException("Ficticio", "ERROR", "ERROR", state));

        var answer = await api.SendAsync(TestApi.Json(File.ReadAllBytes(Path.Combine(Environment.GetEnvironmentVariable("KERASS_CONTRACTS_DIR")!, "examples", "report-ok.json"))));

        Assert.Equal((HttpStatusCode.InternalServerError, "internal_error"), (answer.Status, answer.Code));
    }

    // --- Ayudas ---

    // Como en compose.yaml, con plazos más cortos y dos conexiones: la base de pruebas se comparte.
    private static TestApi NewApi(DatabaseRelay relay, int seconds = 2) =>
        new(database: $"{Connect("kerass_api", "prueba-api", host: "127.0.0.1", pool: 2)};Port={relay.Port};Timeout=2;Command Timeout={seconds}");

    private static Task<Answer> SendAsync(TestApi api, Agent agent, byte[]? report = null) =>
        api.SendAsync(TestApi.Json(report ?? agent.Report()), authorization: "Bearer " + agent.Credential.Reveal()).WaitAsync(Patience, Stop);

    private static Task<Answer> EnrollAsync(TestApi api, string code) =>
        api.SendAsync(TestApi.Json(Encoding.UTF8.GetBytes($$"""{"installation_id":"{{Guid.NewGuid()}}"}""")), authorization: "Bearer " + code, route: Enrollment.Route).WaitAsync(Patience, Stop);

    // Como el agente: repite los mismos bytes. Mientras se descartan las conexiones antiguas, solo se admite un 503.
    private static async Task<Answer> SendUntilSavedAsync(TestApi api, Agent agent, byte[] report)
    {
        for (var attempt = 1; ; attempt++)
        {
            var answer = await SendAsync(api, agent, report);
            if (answer.Status == HttpStatusCode.Accepted || attempt == 20) { return answer; }
            AssertUnavailable(answer);
            await Task.Delay(100, Stop);
        }
    }

    private static void AssertSaved(Answer answer, string status) =>
        Assert.Equal((HttpStatusCode.Accepted, status), (answer.Status, answer.Json.GetProperty("status").ToString()));

    private static void AssertUnavailable(Answer answer)
    {
        Assert.Equal((HttpStatusCode.ServiceUnavailable, "database_unavailable"), (answer.Status, answer.Code));
        Assert.True(answer.RetryAfter > TimeSpan.Zero);
    }

    // "live" no depende de la base. "ready" puede tardar una consulta en descartar una conexión rota.
    private static async Task AssertHealthAsync(TestApi api, HttpStatusCode ready)
    {
        using var client = api.NewClient();
        for (var attempt = 1; ; attempt++)
        {
            using var answer = await client.GetAsync("/health/ready", Stop).WaitAsync(Patience, Stop);
            if (answer.StatusCode == ready) { break; }
            Assert.True(attempt < 20 && ready == HttpStatusCode.OK, $"ready responde {answer.StatusCode}.");
            await Task.Delay(100, Stop);
        }
        using var live = await client.GetAsync("/health/live", Stop);
        Assert.Equal(HttpStatusCode.OK, live.StatusCode);
    }

    private static void AssertCleanLogs(TestApi api) => Assert.DoesNotContain(api.Logs.All, line =>
        line.StartsWith("Kerass.", StringComparison.Ordinal) && line.Contains("|Error|") || line.Contains("kerass_api") || line.Contains("prueba-api") || line.Contains("kerass_agent_"));

    // Con la cuenta de administración y sin pasar por el intermediario.
    private static Task<long> CountAsync(Agent agent) => ReadAsync<long>(AsAdmin, agent.Device, "SELECT count(*) FROM reports WHERE device_id = $1", agent.Device.DeviceId);

    // Copia los bytes entre la API y PostgreSQL, y falla cuando se le pide.
    private sealed class DatabaseRelay : IAsyncDisposable
    {
        private static readonly byte[] Committed = "COMMIT\0"u8.ToArray();

        private readonly CancellationTokenSource finished = new();
        private readonly List<TcpClient> clients = [];
        private readonly (string Host, int Port) target;
        private TcpListener listener = new(IPAddress.Loopback, 0);
        private TaskCompletionSource flow = Open();
        private byte[]? freezeOn;
        private bool loseAnswer;

        public DatabaseRelay()
        {
            var connection = new NpgsqlConnectionStringBuilder(ApiConnection);
            target = (connection.Host!, connection.Port);
            listener.Start();
            Port = ((IPEndPoint)listener.LocalEndpoint).Port;
            _ = AcceptAsync(listener);
        }

        public int Port { get; }

        // Si ha llegado a ocurrir el fallo pedido con FreezeOn o LoseCommitAnswer.
        public bool Triggered { get; private set; }

        // Corta lo que hay y rechaza lo nuevo, como un contenedor detenido.
        public void Stop()
        {
            listener.Stop();
            CutAll();
        }

        public void Start()
        {
            listener = new(IPAddress.Loopback, Port);
            listener.Start();
            _ = AcceptAsync(listener);
        }

        // Acepta conexiones y no deja pasar nada, como un contenedor en pausa. Lo retenido llega al continuar.
        public void Freeze() { lock (clients) { flow = new(TaskCreationOptions.RunContinuationsAsynchronously); } }

        public void Thaw() { lock (clients) { flow.TrySetResult(); } }

        // Se congela justo antes de entregar esa orden a PostgreSQL.
        public void FreezeOn(string order) { lock (clients) { freezeOn = Encoding.ASCII.GetBytes(order); } }

        // PostgreSQL confirma, y la conexión se corta antes de que la API lo sepa.
        public void LoseCommitAnswer() { lock (clients) { loseAnswer = true; } }

        public async ValueTask DisposeAsync()
        {
            await finished.CancelAsync();
            Stop();
        }

        private static TaskCompletionSource Open()
        {
            var open = new TaskCompletionSource();
            open.SetResult();
            return open;
        }

        private void CutAll()
        {
            lock (clients)
            {
                foreach (var client in clients) { client.Dispose(); }
                clients.Clear();
            }
        }

        private async Task AcceptAsync(TcpListener from)
        {
            try { while (true) { _ = ServeAsync(await from.AcceptTcpClientAsync(finished.Token)); } }
            catch (Exception) when (finished.IsCancellationRequested || from != listener || !from.Server.IsBound) { }
        }

        private async Task ServeAsync(TcpClient api)
        {
            var server = new TcpClient();
            lock (clients) { clients.Add(api); clients.Add(server); }
            try
            {
                await server.ConnectAsync(target.Host, target.Port, finished.Token);
                await Task.WhenAny(CopyAsync(api, server, toServer: true), CopyAsync(server, api, toServer: false));
            }
            catch (Exception error) when (error is IOException or SocketException or ObjectDisposedException or OperationCanceledException or InvalidOperationException) { }
            finally
            {
                api.Dispose();
                server.Dispose();
            }
        }

        private async Task CopyAsync(TcpClient from, TcpClient to, bool toServer)
        {
            var buffer = new byte[64 * 1024];
            try
            {
                int size;
                while ((size = await from.GetStream().ReadAsync(buffer, finished.Token)) > 0)
                {
                    Task pass;
                    lock (clients)
                    {
                        var data = buffer.AsSpan(0, size);
                        if (toServer && freezeOn is not null && data.IndexOf(freezeOn) >= 0) { (freezeOn, Triggered) = (null, true); Freeze(); }
                        if (!toServer && loseAnswer && data.IndexOf(Committed) >= 0) { (loseAnswer, Triggered) = (false, true); return; }
                        pass = flow.Task;
                    }
                    await pass.WaitAsync(finished.Token);
                    await to.GetStream().WriteAsync(buffer.AsMemory(0, size), finished.Token);
                }
            }
            catch (Exception error) when (error is IOException or SocketException or ObjectDisposedException or OperationCanceledException or InvalidOperationException) { }
        }
    }
}
