using System.Net;
using System.Net.Http.Json;
using System.Net.Sockets;
using Kerass.Admin;
using Kerass.IntegrationTests;
using Kerass.Itsm;
using Kerass.LeviairSimulator;
using Kerass.Storage;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;
using static Kerass.IntegrationTests.TestIncidents;

namespace Kerass.LeviairTests;

// Integración con el código real de LEVIAIR (bloque 3B.2). Una prueba cada vez, porque comparten el intermediario.
// Ninguna deja dos tickets con la misma referencia en la copia: inspect.sh lo comprueba después en su base de datos.
public sealed class LeviairTests
{
    private static readonly TimeSpan Settle = TicketQueue.SettleTime + TimeSpan.FromSeconds(1);

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    // --- Envío normal ---

    [Theory, InlineData(Target.Simulator), InlineData(Target.Copy)]
    public async Task Un_problema_critico_crea_un_solo_ticket_aunque_llegue_en_varios_informes(Target target)
    {
        await using var leviair = await Platform.StartAsync(target);
        var agent = await WithTicketAsync();
        await SavedAsync(agent, Report(agent, 1, free: 2));
        using var sender = new Sender(agent, leviair.Account);

        Assert.True(await sender.SendAsync());
        await SavedAsync(agent, Report(agent, 2, free: 1));
        Assert.False(await sender.SendAsync());

        Assert.Equal("sent 1", await TicketsAsync(agent));
        Assert.Equal(["login", "create"], await leviair.OperationsAsync());
        await OneTicketAsync(leviair, agent);
    }

    [Theory, InlineData(Target.Simulator), InlineData(Target.Copy)]
    public async Task La_sesion_abierta_se_reutiliza(Target target)
    {
        await using var leviair = await Platform.StartAsync(target);
        using var platform = new LeviairPlatform(leviair.Account);
        var (first, second) = (NewReference(), NewReference());

        await CreateAsync(platform, first);
        await CreateAsync(platform, second);

        Assert.Single((await platform.FindAsync(second, Stop)).TicketIds);
        Assert.Equal(["login", "create", "create", "search"], await leviair.OperationsAsync());
    }

    [Theory, InlineData(Target.Simulator), InlineData(Target.Copy)]
    public async Task Las_advertencias_no_crean_tickets(Target target)
    {
        await using var leviair = await Platform.StartAsync(target);
        var agent = await NewAgentAsync();
        for (var i = 0; i < 3; i++) { await SavedAsync(agent, Report(agent, i, free: 7)); }
        using var sender = new Sender(agent, leviair.Account);

        Assert.False(await sender.SendAsync());

        Assert.Equal(("warning open 0", ""), (await IncidentsAsync(agent), await TicketsAsync(agent)));
        Assert.Empty(await leviair.SeenAsync());
    }

    // KERASS cierra su incidencia, pero no toca el ticket. La base de la copia lo confirma en inspect.sh.
    [Theory, InlineData(Target.Simulator), InlineData(Target.Copy)]
    public async Task Al_resolverse_el_problema_no_se_envia_nada_mas(Target target)
    {
        await using var leviair = await Platform.StartAsync(target);
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, leviair.Account);
        await sender.SendAsync();

        await SavedAsync(agent, Report(agent, 1));
        await SavedAsync(agent, Report(agent, 2));
        sender.Clock.Advance(TimeSpan.FromHours(2));

        Assert.False(await sender.SendAsync());
        Assert.Equal(("critical reports 2", "sent 1"), (await IncidentsAsync(agent), await TicketsAsync(agent)));
        Assert.Equal(["login", "create"], await leviair.OperationsAsync());
    }

    [Theory, InlineData(Target.Simulator), InlineData(Target.Copy)]
    public async Task La_busqueda_no_confunde_referencias_parecidas(Target target)
    {
        await using var leviair = await Platform.StartAsync(target);
        using var platform = new LeviairPlatform(leviair.Account);
        var reference = NewReference();
        var last = reference[^1] == 'A' ? 'B' : 'A';
        var wanted = await CreateAsync(platform, reference);
        await CreateAsync(platform, reference[..^1] + last);
        await CreateAsync(platform, NewReference(), $"menciona {reference} sin corchetes");

        Assert.Equal([wanted], (await platform.FindAsync(reference, Stop)).TicketIds);
        Assert.Empty((await platform.FindAsync(reference[..^1], Stop)).TicketIds);
        // "%" y "_" son comodines en SQL: LEVIAIR debe tratarlos como letras.
        Assert.Empty((await platform.FindAsync(reference[..^1] + "_", Stop)).TicketIds);
        Assert.Empty((await platform.FindAsync(reference[..8] + "%", Stop)).TicketIds);
    }

    // El título más largo que genera KERASS, con caracteres que ocupan más de un byte.
    [Theory, InlineData(Target.Simulator), InlineData(Target.Copy)]
    public async Task Admite_el_titulo_mas_largo_y_cualquier_caracter(Target target)
    {
        await using var leviair = await Platform.StartAsync(target);
        using var platform = new LeviairPlatform(leviair.Account);
        var reference = NewReference();
        var title = $"[{reference}] Crítico: ñ € 🖥 <b>&amp;' \" \\ ";
        title += new string('ñ', 199 - title.Length) + "…";
        Assert.Equal(200, title.Length);

        var created = await platform.CreateAsync(title, "Descripción ficticia\ncon dos líneas", Stop);

        Assert.Equal((TicketOutcome.Done, "done"), Short(created));
        Assert.Equal(created.TicketIds, (await platform.FindAsync(reference, Stop)).TicketIds);
    }

    [Theory, InlineData(Target.Simulator), InlineData(Target.Copy)]
    public async Task Diez_procesos_a_la_vez_no_duplican(Target target)
    {
        await using var leviair = await Platform.StartAsync(target);
        var first = await WithTicketAsync();
        var agents = new List<Agent> { first };
        for (var i = 0; i < 4; i++) { agents.Add(await WithTicketAsync(first.Device.OrganizationId)); }
        var senders = Enumerable.Range(0, 10).Select(_ => new Sender(first, leviair.Account)).ToArray();

        await Task.WhenAll(senders.Select(sender => Task.Run(async () =>
        {
            for (var i = 0; i < 60; i++) { if (!await sender.SendAsync()) { await Task.Delay(100, Stop); } }
        }, Stop)));
        foreach (var sender in senders) { sender.Dispose(); }

        foreach (var agent in agents) { Assert.Equal("sent 1", await TicketsAsync(agent)); }
        Assert.Equal(5, (await leviair.OperationsAsync()).Count(operation => operation == "create"));
    }

    // --- Respuestas perdidas ---

    // El ticket se crea y KERASS no se entera, de cinco formas. La lenta espera los 15 segundos de verdad.
    [Theory]
    [InlineData(Target.Simulator, FaultKind.CutAfter, 0, "no_answer")]
    [InlineData(Target.Simulator, FaultKind.StatusAfter, 0, "service_error")]
    [InlineData(Target.Simulator, FaultKind.LateWork, 500, "no_answer")]
    [InlineData(Target.Copy, FaultKind.CutAfter, 0, "no_answer")]
    [InlineData(Target.Copy, FaultKind.StatusAfter, 0, "service_error")]
    [InlineData(Target.Copy, FaultKind.Garbage, 0, "unreadable_answer")]
    [InlineData(Target.Copy, FaultKind.LateWork, 500, "no_answer")]
    [InlineData(Target.Copy, FaultKind.SlowAnswer, 17_000, "no_answer")]
    public async Task Si_se_pierde_la_respuesta_se_encuentra_el_ticket_y_no_se_crea_otro(Target target, FaultKind kind, int delay, string error)
    {
        await using var leviair = await Platform.StartAsync(target);
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, leviair.Account);
        await leviair.FailAsync("create", new Fault(kind, DelayMs: delay));

        await sender.SendAsync();
        Assert.Equal($"pending 1 uncertain {error}", await TicketsAsync(agent));
        // Antes del margen no se hace nada: la plataforma podría seguir trabajando.
        Assert.False(await sender.SendAsync());
        await Task.Delay(kind == FaultKind.LateWork ? 2_000 : 0, Stop);
        sender.Clock.Advance(Settle);
        Assert.True(await sender.SendAsync());

        Assert.Equal("sent 2", await TicketsAsync(agent));
        Assert.Equal(["login", "create", "search"], await leviair.OperationsAsync());
        await OneTicketAsync(leviair, agent);
    }

    [Theory]
    [InlineData(Target.Simulator, FaultKind.CutBefore, 0, "no_answer")]
    [InlineData(Target.Copy, FaultKind.CutBefore, 0, "no_answer")]
    [InlineData(Target.Copy, FaultKind.Status, 500, "service_error")]
    [InlineData(Target.Copy, FaultKind.Status, 502, "service_error")]
    [InlineData(Target.Copy, FaultKind.Status, 503, "service_error")]
    [InlineData(Target.Copy, FaultKind.Status, 504, "service_error")]
    public async Task Si_no_llego_a_crearse_se_busca_y_despues_se_crea(Target target, FaultKind kind, int status, string error)
    {
        await using var leviair = await Platform.StartAsync(target);
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, leviair.Account);
        await leviair.FailAsync("create", new Fault(kind, status));

        await sender.SendAsync();
        Assert.Equal($"pending 1 uncertain {error}", await TicketsAsync(agent));
        sender.Clock.Advance(Settle);
        await sender.SendAsync();

        Assert.Equal("sent 2", await TicketsAsync(agent));
        Assert.Equal(["login", "create", "search", "create"], await leviair.OperationsAsync());
        await OneTicketAsync(leviair, agent);
    }

    // Si no se puede buscar, tampoco se crea.
    [Theory]
    [InlineData(FaultKind.Status)]
    [InlineData(FaultKind.CutAfter)]
    [InlineData(FaultKind.Garbage)]
    public async Task Sin_poder_buscar_no_se_crea(FaultKind kind)
    {
        await using var leviair = await Platform.StartAsync(Target.Copy);
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, leviair.Account);
        await leviair.FailAsync("create", new Fault(FaultKind.CutAfter));
        await leviair.FailAsync("search", new Fault(kind, 503), new Fault(kind, 503));

        for (var i = 0; i < 4; i++)
        {
            await sender.SendAsync();
            sender.Clock.Advance(TimeSpan.FromMinutes(5));
        }

        Assert.Equal("sent 4", await TicketsAsync(agent));
        Assert.Equal(["login", "create", "search", "search", "search"], await leviair.OperationsAsync());
        await OneTicketAsync(leviair, agent);
    }

    // El proceso muere justo después de reservar, o después de crear el ticket sin haberlo anotado.
    [Theory, InlineData(false), InlineData(true)]
    public async Task Tras_un_reinicio_a_mitad_del_envio_queda_un_solo_ticket(bool created)
    {
        await using var leviair = await Platform.StartAsync(Target.Copy);
        var agent = await WithTicketAsync();
        var lost = await new TicketQueue(AsApi, agent.Device.OrganizationId).ClaimAsync(DateTimeOffset.UtcNow.AddSeconds(5), Stop);
        if (created) { using var dead = new LeviairPlatform(leviair.Account); await dead.CreateAsync(lost!.Title, lost.Description, Stop); }

        using var sender = new Sender(agent, leviair.Account);
        Assert.False(await sender.SendAsync());
        sender.Clock.Advance(TicketQueue.MaxAttemptTime + Settle + TimeSpan.FromSeconds(10));
        Assert.True(await sender.SendAsync());

        Assert.Equal("sent 2", await TicketsAsync(agent));
        Assert.Equal(1, (await leviair.OperationsAsync()).Count(operation => operation == "create"));
        await OneTicketAsync(leviair, agent);
    }

    // --- 401 y 403 ---

    // Con la copia, la respuesta 401 es de LEVIAIR. Un solo intento: al quinto fallo bloquea la cuenta.
    [Theory, InlineData(Target.Simulator), InlineData(Target.Copy)]
    public async Task Una_contrasena_incorrecta_detiene_los_envios_hasta_reanudarlos_a_mano(Target target)
    {
        await using var leviair = await Platform.StartAsync(target);
        var agent = await WithTicketAsync();
        using (var wrong = new Sender(agent, leviair.Account with { Password = "contrasena-incorrecta" }))
        {
            await wrong.SendAsync();
            wrong.Clock.Advance(TimeSpan.FromHours(5));
            Assert.False(await wrong.SendAsync());
        }
        Assert.Equal("pending 1 login_rejected", await TicketsAsync(agent));
        Assert.Equal(["login"], await leviair.OperationsAsync());

        await CliAsync(agent, "itsm", "resume");
        await ReleaseAllAsync(agent);
        using var sender = new Sender(agent, leviair.Account);
        await sender.SendAsync();

        Assert.Equal("sent 2", await TicketsAsync(agent));
        await OneTicketAsync(leviair, agent);
    }

    // Sin cookie, LEVIAIR responde 401; con otro token, 403. KERASS lo arregla en el mismo intento.
    [Theory, InlineData(Target.Simulator), InlineData(Target.Copy)]
    public async Task Una_sesion_perdida_y_un_token_invalido_se_arreglan_en_el_mismo_intento(Target target)
    {
        await using var leviair = await Platform.StartAsync(target);
        using var platform = new LeviairPlatform(leviair.Account);
        await CreateAsync(platform, NewReference());
        await leviair.FailAsync("create", new Fault(FaultKind.ExpireSession), new Fault(FaultKind.ChangeCsrf));
        var reference = NewReference();

        await CreateAsync(platform, reference);

        Assert.Single((await platform.FindAsync(reference, Stop)).TicketIds);
        var seen = await leviair.SeenAsync();
        Assert.Equal(["login", "create", "create", "login", "create", "me", "create", "search"], seen.Select(entry => entry.Operation));
        if (target == Target.Copy) { Assert.Equal([200, 201, 401, 200, 403, 200, 201, 200], seen.Select(entry => entry.Status)); }
    }

    // Caducidad de verdad: la copia cierra la sesión tras 60 segundos sin usarla.
    [Fact]
    public async Task Una_sesion_caducada_se_abre_de_nuevo()
    {
        await using var leviair = await Platform.StartAsync(Target.Copy);
        using var platform = new LeviairPlatform(leviair.Account);
        await CreateAsync(platform, NewReference());
        await Task.Delay(TimeSpan.FromSeconds(63), Stop);

        await CreateAsync(platform, NewReference());

        Assert.Equal(["login 200", "create 201", "create 401", "login 200", "create 201"], (await leviair.SeenAsync()).Select(seen => $"{seen.Operation} {seen.Status}"));
    }

    // LEVIAIR da a todos los roles permiso para crear: este 403 lo pone el intermediario.
    [Theory, InlineData(Target.Simulator), InlineData(Target.Copy)]
    public async Task Un_403_por_permisos_no_se_repite_solo(Target target)
    {
        await using var leviair = await Platform.StartAsync(target);
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, leviair.Account);
        await leviair.FailAsync("create", new Fault(FaultKind.Status, 403));

        await sender.SendAsync();
        sender.Clock.Advance(TimeSpan.FromDays(1));
        Assert.False(await sender.SendAsync());
        Assert.Equal("failed 1 forbidden", await TicketsAsync(agent));

        await CliAsync(agent, "ticket", "retry", "--ticket", $"{await ReadAsync<Guid>(AsAdmin, agent.Device, "SELECT id FROM tickets")}");
        Assert.True(await sender.SendAsync());
        await OneTicketAsync(leviair, agent);
    }

    // Una categoría que no existe: el 422 es de LEVIAIR.
    [Theory, InlineData(Target.Simulator), InlineData(Target.Copy)]
    public async Task Una_categoria_inexistente_se_rechaza_y_no_se_repite(Target target)
    {
        await using var leviair = await Platform.StartAsync(target);
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, leviair.Account with { CategoryId = 9_999 });

        await sender.SendAsync();
        sender.Clock.Advance(TimeSpan.FromDays(1));

        Assert.False(await sender.SendAsync());
        Assert.Equal("failed 1 invalid_ticket", await TicketsAsync(agent));
    }

    // --- 429 ---

    [Theory]
    [InlineData(Target.Simulator, "login")]
    [InlineData(Target.Simulator, "create")]
    [InlineData(Target.Copy, "login")]
    [InlineData(Target.Copy, "create")]
    public async Task Con_429_se_respeta_la_espera(Target target, string operation)
    {
        await using var leviair = await Platform.StartAsync(target);
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, leviair.Account);
        await leviair.FailAsync(operation, new Fault(FaultKind.Status, 429, RetryAfter: 600));

        await sender.SendAsync();
        Assert.Equal("pending 1 rate_limited", await TicketsAsync(agent));
        sender.Clock.Advance(TimeSpan.FromSeconds(590));
        Assert.False(await sender.SendAsync());
        sender.Clock.Advance(TimeSpan.FromSeconds(15));
        Assert.True(await sender.SendAsync());

        await OneTicketAsync(leviair, agent);
    }

    // El bloqueo real de LEVIAIR: cinco contraseñas incorrectas. Con un correo inventado, para no bloquear la cuenta de KERASS.
    [Fact]
    public async Task El_429_de_LEVIAIR_se_entiende_y_se_respeta()
    {
        await using var leviair = await Platform.StartAsync(Target.Copy);
        var blocked = leviair.Account with { Email = $"nadie-{Guid.NewGuid():N}@leviair-copia.example", Password = "contrasena-incorrecta" };
        for (var i = 0; i < 5; i++) { using var attempt = new LeviairPlatform(blocked); Assert.Equal("login_rejected", (await attempt.FindAsync("KERASS-X", Stop)).Code); }

        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, blocked);
        await sender.SendAsync();

        Assert.Equal([401, 401, 401, 401, 401, 429], (await leviair.SeenAsync()).Select(seen => seen.Status));
        Assert.Equal("pending 1 rate_limited", await TicketsAsync(agent));
        // Se respeta lo que pide LEVIAIR, hasta 15 minutos, y no la espera propia de un minuto.
        var wait = await ReadAsync<double>(AsAdmin, agent.Device, "SELECT extract(epoch FROM wait_until - now())::float8 FROM itsm_status");
        Assert.InRange(wait, 800, 905);
        Assert.False(await sender.SendAsync());
    }

    // --- Privacidad ---

    [Fact]
    public async Task Solo_salen_los_cuatro_campos_y_ningun_identificador()
    {
        await using var leviair = await Platform.StartAsync(Target.Copy);
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, leviair.Account);
        await sender.SendAsync();

        var seen = await leviair.SeenAsync();
        Assert.Equal(["email", "password"], seen[0].Fields);
        Assert.Equal(["categoryId", "description", "title", "type"], seen[1].Fields.Order());
        Assert.All(seen, entry => Assert.Empty(entry.Headers.Except(["Content-Length", "Content-Type", "Cookie", "Host", "Transfer-Encoding", "X-CSRF-Token"])));

        var text = await ReadAsync<string>(AsAdmin, agent.Device, "SELECT title || E'\\n' || description FROM tickets");
        Assert.Matches("""
            \A\[(KERASS-[0-9A-Z]{12})\] Crítico: queda muy poco espacio en C: en Puesto ficticio
            KERASS ha detectado un problema en un equipo\.

            Problema: queda muy poco espacio en C:
            Gravedad: crítica
            Equipo: Puesto ficticio
            Detectado: \d\d/\d\d/\d{4} \d\d:\d\d UTC
            Referencia: \1

            Ticket creado automáticamente\. KERASS no lo actualiza ni lo cierra\.\z
            """.ReplaceLineEndings("\n"), text);
        foreach (var hidden in new[] { $"{agent.Device.DeviceId}", $"{agent.Device.OrganizationId}", $"{agent.Installation}", agent.Credential.Reveal() }) { Assert.DoesNotContain(hidden, text, StringComparison.OrdinalIgnoreCase); }
        Assert.DoesNotContain(sender.Logs.All, line => line.Contains("KERASS-", StringComparison.Ordinal) || line.Contains(CopyPlatform.Email, StringComparison.Ordinal) || line.Contains(leviair.Account.Password, StringComparison.Ordinal));
    }

    // --- Conexión y aislamiento ---

    // Un certificado desconocido o de otro nombre se rechaza antes de enviar la contraseña.
    [Theory]
    [InlineData("https://leviair-copia:8444")]
    [InlineData("https://otro-nombre:8443")]
    public async Task Un_certificado_que_no_vale_impide_conectar(string address)
    {
        await using var leviair = await Platform.StartAsync(Target.Copy);
        using var platform = new LeviairPlatform(leviair.Account with { Address = new(address) });

        Assert.Equal((TicketOutcome.Unavailable, "unreachable"), Short(await platform.CreateAsync("t", "d", Stop)));
        Assert.Empty(await leviair.SeenAsync());
    }

    [Theory]
    [InlineData("GET", "/")]
    [InlineData("GET", "/api/v1/health")]
    [InlineData("GET", "/api/v1/users")]
    [InlineData("GET", "/api/v1/tickets/1")]
    [InlineData("GET", "/api/v1/tickets?perPage=100&requester=1")]
    [InlineData("GET", "/api/v1/auth/../users")]
    [InlineData("GET", "/api/v1/auth%2F..%2Fusers")]
    [InlineData("GET", "//api/v1/tickets")]
    [InlineData("GET", "http://php:9000/api/v1/tickets")]
    [InlineData("POST", "/api/v1/tickets/1/comments")]
    [InlineData("POST", "/api/v1/tickets/1/status")]
    [InlineData("POST", "/api/v1/auth/logout")]
    [InlineData("PATCH", "/api/v1/tickets/1")]
    [InlineData("DELETE", "/api/v1/tickets")]
    [InlineData("CONNECT", "nginx:80")]
    public async Task El_intermediario_solo_deja_pasar_lo_necesario(string method, string target)
    {
        await using var leviair = await Platform.StartAsync(Target.Copy);

        // A mano: HttpClient corregiría algunas de estas rutas.
        using var client = new TcpClient();
        await client.ConnectAsync(CopyPlatform.Address.Host, CopyPlatform.Address.Port, Stop);
        await using var secure = new System.Net.Security.SslStream(client.GetStream());
        await secure.AuthenticateAsClientAsync(CopyPlatform.Address.Host);
        var host = method == "CONNECT" ? target : target.StartsWith("http", StringComparison.Ordinal) ? "php:9000" : "leviair-copia:8443";
        await secure.WriteAsync(System.Text.Encoding.ASCII.GetBytes($"{method} {target} HTTP/1.1\r\nHost: {host}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"), Stop);
        using var reader = new StreamReader(secure);
        var answer = await reader.ReadLineAsync(Stop);

        // 400 si el servidor web ni siquiera admite la petición.
        Assert.Contains(answer?.Split(' ')[1], new[] { "404", "400" });
        Assert.DoesNotContain(await leviair.OperationsAsync(), operation => operation != "blocked");
    }

    [Fact]
    public async Task El_control_del_intermediario_exige_su_clave()
    {
        await using var leviair = await Platform.StartAsync(Target.Copy);
        using var client = new HttpClient { BaseAddress = new("http://leviair-copia:9100") };

        Assert.Equal(HttpStatusCode.Unauthorized, (await client.GetAsync("journal", Stop)).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized, (await client.PostAsJsonAsync("faults/create", new Fault(FaultKind.CutAfter), Stop)).StatusCode);
    }

    // Desde la red de KERASS no existen los servicios de LEVIAIR. Las direcciones IP las prueba walkthrough.sh.
    [Theory, InlineData("nginx"), InlineData("php"), InlineData("mysql")]
    public async Task KERASS_no_conoce_los_servicios_de_LEVIAIR(string name) =>
        await Assert.ThrowsAnyAsync<SocketException>(() => Dns.GetHostAddressesAsync(name, Stop));

    // --- Ayudas ---

    private static (TicketOutcome, string) Short(TicketAnswer answer) => (answer.Outcome, answer.Code);

    // Con el mismo formato que las de KERASS.
    private static string NewReference() => "KERASS-" + Guid.NewGuid().ToString("N")[..12].ToUpperInvariant();

    private static async Task<string> CreateAsync(LeviairPlatform platform, string reference, string text = "prueba del adaptador")
    {
        var answer = await platform.CreateAsync($"[{reference}] {text}", "Ticket ficticio.", Stop);
        Assert.Equal((TicketOutcome.Done, "done"), Short(answer));
        return Assert.Single(answer.TicketIds);
    }

    // La plataforma tiene exactamente un ticket con esa referencia y es el que KERASS ha anotado.
    private static async Task OneTicketAsync(Platform leviair, Agent agent)
    {
        using var platform = new LeviairPlatform(leviair.Account);
        var found = await platform.FindAsync(await ReadAsync<string>(AsAdmin, agent.Device, "SELECT reference FROM tickets"), Stop);
        Assert.Equal((TicketOutcome.Done, "done"), Short(found));
        Assert.Equal(await ReadAsync<string>(AsAdmin, agent.Device, "SELECT external_id FROM tickets WHERE NOT duplicated"), Assert.Single(found.TicketIds));
    }

    private static async Task CliAsync(Agent agent, params string[] args)
    {
        using var output = new StringWriter();
        Assert.Equal(AdminCli.Done, await new AdminCli(AsAdmin, output, output, false).RunAsync([.. args, "--organization", $"{agent.Device.OrganizationId}"], Stop));
    }
}
