using Kerass.Admin;
using Kerass.Api;
using Kerass.Itsm;
using Kerass.LeviairSimulator;
using Kerass.Storage;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;
using static Kerass.IntegrationTests.TestIncidents;

namespace Kerass.IntegrationTests;

// Envío de encargos al simulador, con PostgreSQL real (entregas B y C de 3B.1).
public sealed class TicketTests
{
    private static readonly TimeSpan Settle = TicketQueue.SettleTime + TimeSpan.FromSeconds(1);

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    // --- Envío normal ---

    [Fact]
    public async Task Un_encargo_crea_un_ticket_y_no_se_repite()
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, itsm);

        Assert.True(await sender.SendAsync());
        Assert.False(await sender.SendAsync());

        var ticket = Assert.Single(itsm.Simulator.Tickets);
        Assert.Equal((await TextAsync(agent), Simulator.Category), ((ticket.Title, ticket.Description), ticket.CategoryId));
        Assert.Equal("sent 1", await TicketsAsync(agent));
        Assert.Equal("1", await ReadAsync<string>(AsAdmin, agent.Device, "SELECT external_id FROM tickets"));
        Assert.Equal(["login", "create"], itsm.Simulator.Requests);
        Assert.Empty(itsm.Simulator.Mistakes);
    }

    // Decisión 3: resuelto antes del primer intento, no hay ticket.
    [Fact]
    public async Task Lo_que_se_resuelve_antes_del_primer_intento_no_crea_ticket()
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        await SavedAsync(agent, Report(agent, 1));
        await SavedAsync(agent, Report(agent, 2));
        using var sender = new Sender(agent, itsm);

        Assert.False(await sender.SendAsync());

        Assert.Equal("cancelled 0", await TicketsAsync(agent));
        Assert.Empty(itsm.Simulator.Requests);
    }

    [Fact]
    public async Task Lo_que_se_resuelve_despues_del_primer_intento_sigue_su_curso()
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, itsm);
        itsm.Simulator.Fail("create", new Fault(FaultKind.CutAfter));
        await sender.SendAsync();

        await SavedAsync(agent, Report(agent, 1));
        await SavedAsync(agent, Report(agent, 2));
        sender.Clock.Advance(Settle);
        await sender.SendAsync();

        Assert.Equal(("critical reports 2", "sent 2"), (await IncidentsAsync(agent), await TicketsAsync(agent)));
        Assert.Single(itsm.Simulator.Tickets);
    }

    // La cancelación espera a que termine la reserva, y entonces ya no puede cancelar.
    [Fact]
    public async Task Reservar_y_cancelar_a_la_vez_nunca_deja_un_ticket_cancelado_y_enviado()
    {
        for (var i = 0; i < 15; i++)
        {
            var agent = await WithTicketAsync();
            await SavedAsync(agent, Report(agent, 1));
            var queue = new TicketQueue(AsApi, agent.Device.OrganizationId);

            var claim = Task.Run(() => queue.ClaimAsync(DateTimeOffset.UtcNow.AddSeconds(5), Stop), Stop);
            var resolve = Task.Run(() => SaveAsync(agent, Report(agent, 2)), Stop);
            var ticket = await claim;
            Assert.Equal(SaveResult.Saved, await resolve);

            Assert.Equal(ticket is null ? "cancelled 0" : "sending 1", await TicketsAsync(agent));
        }
    }

    // --- Sin duplicados ---

    // El ticket se crea y la respuesta se pierde de cuatro formas distintas.
    [Theory]
    [InlineData(FaultKind.CutAfter, "no_answer")]
    [InlineData(FaultKind.SlowAnswer, "no_answer")]
    [InlineData(FaultKind.StatusAfter, "service_error")]
    [InlineData(FaultKind.Garbage, "unreadable_answer")]
    public async Task Si_se_pierde_la_respuesta_se_busca_el_ticket_y_no_se_crea_otro(FaultKind kind, string error)
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, itsm);
        itsm.Simulator.Fail("create", new Fault(kind, DelayMs: 3_000));

        await sender.SendAsync();
        Assert.Equal($"pending 1 uncertain {error}", await TicketsAsync(agent));
        // No se busca demasiado pronto: la plataforma podría seguir trabajando.
        sender.Clock.Advance(TimeSpan.FromSeconds(110));
        Assert.False(await sender.SendAsync());
        sender.Clock.Advance(Settle);
        Assert.True(await sender.SendAsync());

        Assert.Equal("sent 2", await TicketsAsync(agent));
        Assert.Single(itsm.Simulator.Tickets);
        Assert.Equal(1, itsm.Simulator.Requests.Count(request => request == "create"));
    }

    [Fact]
    public async Task Si_el_corte_fue_antes_de_crearlo_se_crea_despues_de_buscarlo()
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, itsm);
        itsm.Simulator.Fail("create", new Fault(FaultKind.CutBefore));

        await sender.SendAsync();
        sender.Clock.Advance(Settle);
        await sender.SendAsync();

        Assert.Equal("sent 2", await TicketsAsync(agent));
        Assert.Single(itsm.Simulator.Tickets);
        Assert.Equal(["login", "create", "search", "create"], itsm.Simulator.Requests);
    }

    // La plataforma corta y termina el trabajo más tarde, pero dentro del margen.
    [Fact]
    public async Task Un_ticket_creado_con_retraso_tambien_se_encuentra()
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, itsm);
        itsm.Simulator.Fail("create", new Fault(FaultKind.LateWork, DelayMs: 300));

        await sender.SendAsync();
        await WaitUntilAsync(() => itsm.Simulator.Tickets.Count == 1);
        sender.Clock.Advance(Settle);
        await sender.SendAsync();

        Assert.Equal("sent 2", await TicketsAsync(agent));
        Assert.Single(itsm.Simulator.Tickets);
    }

    // Si no se puede buscar, tampoco se crea.
    [Theory]
    [InlineData(FaultKind.Status)]
    [InlineData(FaultKind.CutAfter)]
    [InlineData(FaultKind.Garbage)]
    public async Task Sin_poder_buscar_no_se_crea(FaultKind kind)
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, itsm);
        itsm.Simulator.Fail("create", new Fault(FaultKind.CutAfter));
        itsm.Simulator.Fail("search", new Fault(kind), new Fault(kind));

        for (var i = 0; i < 4; i++)
        {
            await sender.SendAsync();
            Assert.Equal(1, itsm.Simulator.Requests.Count(request => request == "create"));
            sender.Clock.Advance(TimeSpan.FromMinutes(5));
        }

        Assert.Equal("sent 4", await TicketsAsync(agent));
        Assert.Single(itsm.Simulator.Tickets);
    }

    [Fact]
    public async Task Varios_tickets_con_la_misma_referencia_quedan_senalados()
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, itsm);
        itsm.Simulator.Fail("create", new Fault(FaultKind.CutAfter));
        await sender.SendAsync();
        // Alguien lo ha creado otra vez por su cuenta.
        using (var other = new LeviairPlatform(itsm.Account)) { await other.CreateAsync((await TextAsync(agent)).Title, "copia", Stop); }

        sender.Clock.Advance(Settle);
        await sender.SendAsync();

        Assert.Equal("1 true", await ReadAsync<string>(AsAdmin, agent.Device, "SELECT external_id || ' ' || duplicated FROM tickets"));
    }

    // --- Reinicios ---

    // El proceso muere justo después de reservar, o después de crear el ticket sin haberlo anotado.
    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Tras_un_reinicio_a_mitad_del_envio_queda_un_solo_ticket(bool created)
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        var queue = new TicketQueue(AsApi, agent.Device.OrganizationId);
        var lost = await queue.ClaimAsync(DateTimeOffset.UtcNow.AddSeconds(5), Stop);
        if (created) { using var platform = new LeviairPlatform(itsm.Account); await platform.CreateAsync(lost!.Title, lost.Description, Stop); }

        using var sender = new Sender(agent, itsm);
        // La reserva sigue viva: otro proceso no la toca.
        Assert.False(await sender.SendAsync());
        sender.Clock.Advance(TicketQueue.MaxAttemptTime + Settle + TimeSpan.FromSeconds(10));
        Assert.True(await sender.SendAsync());

        Assert.Equal("sent 2", await TicketsAsync(agent));
        Assert.Single(itsm.Simulator.Tickets);
        Assert.Contains("search", itsm.Simulator.Requests);
        // El proceso que se creía muerto vuelve: ya no puede cambiar nada.
        Assert.False(await queue.FailedAsync(lost!, "tarde", Stop));
        Assert.Equal("sent 2", await TicketsAsync(agent));
    }

    // Un proceso muy lento pierde su reserva. Cuando vuelve, otro ya se ocupa y no debe molestarlo.
    [Fact]
    public async Task Quien_pierde_la_reserva_no_cambia_el_envio_de_otro()
    {
        var agent = await WithTicketAsync();
        var queue = new TicketQueue(AsApi, agent.Device.OrganizationId);
        var now = DateTimeOffset.UtcNow.AddSeconds(5);
        var slow = await queue.ClaimAsync(now, Stop);
        var current = await queue.ClaimAsync(now.AddMinutes(3), Stop);
        Assert.True(current!.MustSearch);

        Assert.False(await queue.SentAsync(slow!, "1", false, now, Stop));
        Assert.False(await queue.FailedAsync(slow!, "tarde", Stop));
        Assert.False(await queue.RetryLaterAsync(slow!, "tarde", true, now, Stop));
        Assert.False(await queue.WaitAllAsync(slow!, "tarde", null, now, Stop));
        Assert.False(await queue.PauseAsync(slow!, "tarde", now, Stop));

        Assert.Equal("sending 2 uncertain interrupted", await TicketsAsync(agent));
        Assert.False(await ReadAsync<bool>(AsAdmin, agent.Device, "SELECT paused_at IS NOT NULL OR wait_until IS NOT NULL FROM itsm_status"));
        Assert.True(await queue.SentAsync(current, "1", false, now, Stop));
    }

    [Fact]
    public async Task Con_la_plataforma_apagada_se_espera_y_al_volver_se_envia()
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        await itsm.StopSimulatorAsync();
        using (var sender = new Sender(agent, itsm))
        {
            Assert.True(await sender.SendAsync());
            Assert.Equal("pending 1 unreachable", await TicketsAsync(agent));
            Assert.False(await sender.SendAsync());
        }
        // Mientras tanto, los informes se siguen guardando.
        await SavedAsync(agent, Report(agent, 1, free: 2));
        await itsm.StartSimulatorAsync();

        // Un proceso nuevo recuerda la espera, porque está en la base.
        using var restarted = new Sender(agent, itsm);
        Assert.False(await restarted.SendAsync());
        restarted.Clock.Advance(TimeSpan.FromMinutes(2));
        await restarted.SendAsync();

        Assert.Equal("sent 2", await TicketsAsync(agent));
        Assert.Single(itsm.Simulator.Tickets);
    }

    [Fact]
    public async Task El_simulador_conserva_sus_tickets_al_reiniciarse()
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, itsm);
        itsm.Simulator.Fail("create", new Fault(FaultKind.CutAfter));
        await sender.SendAsync();

        await itsm.StopSimulatorAsync();
        await itsm.StartSimulatorAsync();
        sender.Clock.Advance(Settle);
        await sender.SendAsync();

        // También ha perdido la sesión: hay que abrir otra.
        Assert.Equal(["search", "login", "search"], itsm.Simulator.Requests);
        Assert.Equal("sent 2", await TicketsAsync(agent));
        Assert.Single(itsm.Simulator.Tickets);
    }

    [Fact]
    public async Task Diez_procesos_a_la_vez_no_duplican()
    {
        await using var itsm = await TestItsm.StartAsync();
        var first = await WithTicketAsync();
        var agents = new List<Agent> { first };
        for (var i = 0; i < 4; i++) { agents.Add(await WithTicketAsync(first.Device.OrganizationId)); }
        var senders = Enumerable.Range(0, 10).Select(_ => new Sender(first, itsm)).ToArray();

        await Task.WhenAll(senders.Select(sender => Task.Run(async () =>
        {
            for (var i = 0; i < 100 && itsm.Simulator.Tickets.Count < 5; i++) { if (!await sender.SendAsync()) { await Task.Delay(20, Stop); } }
        }, Stop)));
        foreach (var sender in senders) { await sender.SendAllAsync(); sender.Dispose(); }

        Assert.Equal(5, itsm.Simulator.Tickets.Select(ticket => ticket.Title).Distinct().Count());
        Assert.Equal(5, itsm.Simulator.Tickets.Count);
        foreach (var agent in agents) { Assert.Equal("sent 1", await TicketsAsync(agent)); }
    }

    [Fact]
    public async Task Solo_hay_un_envio_en_marcha_por_organizacion()
    {
        var (first, stranger) = (await WithTicketAsync(), await WithTicketAsync());
        await WithTicketAsync(first.Device.OrganizationId);
        var (queue, other) = (new TicketQueue(AsApi, first.Device.OrganizationId), new TicketQueue(AsApi, stranger.Device.OrganizationId));
        var now = DateTimeOffset.UtcNow.AddSeconds(5);

        var ticket = await queue.ClaimAsync(now, Stop);
        Assert.NotNull(ticket);
        Assert.Null(await queue.ClaimAsync(now, Stop));
        Assert.NotNull(await other.ClaimAsync(now, Stop));
        // Tampoco se puede terminar el envío de otra organización.
        Assert.False(await other.SentAsync(ticket, "1", false, now, Stop));
        Assert.True(await queue.SentAsync(ticket, "1", false, now, Stop));
        Assert.NotNull(await queue.ClaimAsync(now, Stop));
    }

    // --- Límites, esperas y pausas ---

    [Fact]
    public async Task No_se_envian_mas_de_veinte_por_hora_y_la_cuenta_sobrevive_a_un_reinicio()
    {
        await using var itsm = await TestItsm.StartAsync();
        var first = await WithTicketAsync();
        for (var i = 0; i < 21; i++) { await WithTicketAsync(first.Device.OrganizationId); }
        // Uno dudoso también cuenta: puede haberse creado.
        itsm.Simulator.Fail("create", new Fault(FaultKind.CutAfter));

        using (var sender = new Sender(first, itsm)) { for (var i = 0; i < 25; i++) { await sender.SendAsync(); } }
        Assert.Equal(20, itsm.Simulator.Tickets.Count);

        using var restarted = new Sender(first, itsm);
        restarted.Clock.Advance(TimeSpan.FromMinutes(50));
        // Solo se aclara el dudoso, que ya ocupaba su sitio.
        await restarted.SendAllAsync();
        Assert.Equal(20, itsm.Simulator.Tickets.Count);
        restarted.Clock.Advance(TimeSpan.FromMinutes(11));
        await restarted.SendAllAsync();
        Assert.Equal(22, itsm.Simulator.Tickets.Count);
        Assert.Equal(22, itsm.Simulator.Tickets.Select(ticket => ticket.Title).Distinct().Count());
    }

    [Theory]
    [InlineData("login")]
    [InlineData("create")]
    public async Task Con_429_se_respeta_la_espera_que_pide(string operation)
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, itsm);
        itsm.Simulator.Fail(operation, new Fault(FaultKind.Status, 429, RetryAfter: 600));

        await sender.SendAsync();
        Assert.Equal("pending 1 rate_limited", await TicketsAsync(agent));
        sender.Clock.Advance(TimeSpan.FromSeconds(590));
        Assert.False(await sender.SendAsync());
        sender.Clock.Advance(TimeSpan.FromSeconds(15));
        Assert.True(await sender.SendAsync());

        Assert.Single(itsm.Simulator.Tickets);
    }

    [Theory]
    [InlineData(1, 1)]
    [InlineData(2, 2)]
    [InlineData(3, 4)]
    [InlineData(7, 60)]
    [InlineData(1_000, 60)]
    public void La_espera_crece_hasta_una_hora(int attempts, int minutes) => Assert.Equal(TimeSpan.FromMinutes(minutes), TicketQueue.Delay(attempts));

    // Con la contraseña mal, un solo intento: LEVIAIR bloquea al quinto.
    [Fact]
    public async Task Una_cuenta_rechazada_detiene_todo_hasta_que_se_reanuda_a_mano()
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        await WithTicketAsync(agent.Device.OrganizationId);
        itsm.Simulator.AcceptedPassword = "otra";
        for (var i = 0; i < 3; i++)
        {
            // Tampoco insiste después de reiniciar.
            using var sender = new Sender(agent, itsm);
            sender.Clock.Advance(TimeSpan.FromHours(5 * i));
            await sender.SendAllAsync();
        }
        Assert.Equal(["login"], itsm.Simulator.Requests);
        Assert.Equal("pending 1 login_rejected", await TicketsAsync(agent));
        Assert.Contains("en pausa desde", await CliAsync(agent, "itsm", "status"));

        itsm.Simulator.AcceptedPassword = Simulator.Password;
        Assert.Contains("reanudado", await CliAsync(agent, "itsm", "resume"));
        Assert.Contains("no estaba en pausa", await CliAsync(agent, "itsm", "resume"));
        using var resumed = new Sender(agent, itsm);
        resumed.Clock.Advance(TimeSpan.FromSeconds(5));
        await resumed.SendAllAsync();

        Assert.Equal(2, itsm.Simulator.Tickets.Count);
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, agent.Device, "SELECT count(*) FROM audit_log WHERE action = 'itsm.resumed'"));
    }

    [Theory]
    [InlineData(422, "invalid_ticket")]
    [InlineData(403, "forbidden")]
    [InlineData(404, "unexpected_answer")]
    public async Task Un_rechazo_no_se_repite_solo_y_se_puede_reintentar_a_mano(int status, string error)
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, itsm);
        itsm.Simulator.Fail("create", new Fault(FaultKind.Status, status));

        await sender.SendAsync();
        sender.Clock.Advance(TimeSpan.FromDays(1));
        Assert.False(await sender.SendAsync());
        Assert.Equal($"failed 1 {error}", await TicketsAsync(agent));

        var id = (await ReadAsync<Guid>(AsAdmin, agent.Device, "SELECT id FROM tickets")).ToString();
        Assert.Contains("Se volverá a intentar", await CliAsync(agent, "ticket", "retry", "--ticket", id));
        Assert.Contains("no ha fallado", await CliAsync(agent, "ticket", "retry", "--ticket", id));
        Assert.True(await sender.SendAsync());

        Assert.Equal("sent 2", await TicketsAsync(agent));
        // Antes de crearlo, lo busca.
        Assert.Equal(["login", "create", "search", "create"], itsm.Simulator.Requests);
        Assert.Contains("ticket.retried", await ReadAsync<string>(AsAdmin, agent.Device, "SELECT string_agg(action, ',') FROM audit_log"));
    }

    // --- Sesión ---

    [Fact]
    public async Task Una_sesion_caducada_o_un_token_antiguo_se_arreglan_en_el_mismo_intento()
    {
        await using var itsm = await TestItsm.StartAsync();
        using var platform = new LeviairPlatform(itsm.Account);
        Assert.Equal(TicketOutcome.Done, (await platform.CreateAsync("[KERASS-A] uno", "x", Stop)).Outcome);
        itsm.Simulator.Requests.Clear();

        itsm.Simulator.Fail("create", new Fault(FaultKind.ExpireSession), new Fault(FaultKind.ChangeCsrf));
        Assert.Equal(["2"], (await platform.CreateAsync("[KERASS-B] dos", "x", Stop)).TicketIds);

        // Sesión perdida → inicio de sesión → token cambiado → token nuevo → creado.
        Assert.Equal(["create", "login", "create", "me", "create"], itsm.Simulator.Requests);
        Assert.Equal(2, itsm.Simulator.Tickets.Count);
    }

    [Fact]
    public async Task Una_sesion_que_nunca_vale_no_entra_en_un_bucle()
    {
        await using var itsm = await TestItsm.StartAsync();
        using var platform = new LeviairPlatform(itsm.Account);
        itsm.Simulator.Fail("create", new Fault(FaultKind.ExpireSession), new Fault(FaultKind.ExpireSession));

        Assert.Equal((TicketOutcome.LoginRejected, "session_rejected"), Short(await platform.CreateAsync("t", "d", Stop)));
        Assert.Equal(["login", "create"], itsm.Simulator.Requests);
    }

    [Fact]
    public async Task La_busqueda_no_confunde_referencias_parecidas()
    {
        await using var itsm = await TestItsm.StartAsync();
        using var platform = new LeviairPlatform(itsm.Account);
        foreach (var title in new[] { "[KERASS-000000000001] a", "[KERASS-000000000002] b", "KERASS-000000000003 sin corchetes" }) { await platform.CreateAsync(title, "x", Stop); }

        Assert.Equal(["2"], (await platform.FindAsync("KERASS-000000000002", Stop)).TicketIds);
        Assert.Empty((await platform.FindAsync("KERASS-000000000003", Stop)).TicketIds);
        Assert.Empty((await platform.FindAsync("KERASS-00000000000", Stop)).TicketIds);
    }

    [Theory]
    [InlineData("http://leviair.example")]
    [InlineData("http://host.docker.internal:8080")]
    [InlineData("http://192.0.2.10")]
    [InlineData("ftp://127.0.0.1")]
    public void Sin_cifrar_solo_se_admite_este_equipo(string address) =>
        Assert.Throws<ArgumentException>(() => new LeviairPlatform(new(new(address), "a", "b", 1)));

    // --- Registros ---

    [Fact]
    public async Task Los_registros_no_contienen_nada_del_ticket_ni_de_la_cuenta()
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await WithTicketAsync();
        using var sender = new Sender(agent, itsm);
        itsm.Simulator.Fail("create", new Fault(FaultKind.CutAfter));
        await sender.SendAsync();
        sender.Clock.Advance(Settle);
        await sender.SendAsync();

        Assert.Equal(["Tickets|Information|Ticket: resultado no_answer, intento 1|", "Tickets|Information|Ticket: resultado done, intento 2|"], sender.Logs.All);
        Assert.DoesNotContain(Simulator.Password, $"{itsm.Account}");
    }

    // --- Consulta con la herramienta ---

    [Fact]
    public async Task La_herramienta_muestra_y_cierra_incidencias()
    {
        var agent = await WithTicketAsync();
        var id = (await ReadAsync<Guid>(AsAdmin, agent.Device, "SELECT id FROM incidents")).ToString();
        Assert.Matches($@"{id}\s+abierta\s+crítica\s+disk\.low_space\s+C:\s+.*Puesto ficticio", await CliAsync(agent, "incident", "list"));
        Assert.Matches(@"KERASS-[0-9A-Z]{12}\s+pendiente\s+0\s+-", await CliAsync(agent, "ticket", "list"));

        Assert.Contains("Incidencia cerrada", await CliAsync(agent, "incident", "close", "--incident", id));
        Assert.Contains("ya estaba cerrada", await CliAsync(agent, "incident", "close", "--incident", id));

        Assert.Contains("cerrada a mano", await CliAsync(agent, "incident", "list"));
        Assert.Equal("cancelled 0", await TicketsAsync(agent));
        Assert.Matches(@"Cancelados:\s+1\n", await CliAsync(agent, "itsm", "status"));
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, agent.Device, "SELECT count(*) FROM audit_log WHERE action = 'incident.closed'"));
    }

    [Fact]
    public async Task La_herramienta_no_distingue_lo_ajeno_de_lo_que_no_existe()
    {
        var (mine, stranger) = (await NewAgentAsync(), await WithTicketAsync());
        var (incident, ticket) = (await ReadAsync<Guid>(AsAdmin, stranger.Device, "SELECT id FROM incidents"), await ReadAsync<Guid>(AsAdmin, stranger.Device, "SELECT id FROM tickets"));

        foreach (var id in new[] { incident, Guid.NewGuid() }) { Assert.Equal((AdminCli.Rejected, "No existe esa incidencia en esa organización."), await FailAsync(mine, "incident", "close", "--incident", $"{id}")); }
        foreach (var id in new[] { ticket, Guid.NewGuid() }) { Assert.Equal((AdminCli.Rejected, "No existe ese ticket en esa organización."), await FailAsync(mine, "ticket", "retry", "--ticket", $"{id}")); }
        Assert.Contains("No hay incidencias", await CliAsync(mine, "incident", "list"));
        Assert.Contains("No hay tickets", await CliAsync(mine, "ticket", "list"));
        Assert.Contains("activo", await CliAsync(mine, "itsm", "status"));
    }

    // --- De extremo a extremo, con la API real ---

    [Fact]
    public async Task Un_informe_critico_por_HTTP_acaba_en_un_solo_ticket()
    {
        await using var itsm = await TestItsm.StartAsync();
        var agent = await NewAgentAsync();
        using var api = NewApi(agent, itsm);
        var report = Report(agent, 0, free: 2);

        for (var i = 0; i < 3; i++) { Assert.Equal(202, (int)(await PostAsync(api, agent, report)).Status); }
        await PostAsync(api, agent, Report(agent, 1, free: 2));
        // El encargo sale en la siguiente vuelta de la tarea, de 10 segundos.
        await WaitUntilAsync(() => itsm.Simulator.Tickets.Count > 0, seconds: 25);

        await Task.Delay(500, Stop);
        Assert.Single(itsm.Simulator.Tickets);
        Assert.Equal("sent 1", await TicketsAsync(agent));
        var reference = await ReadAsync<string>(AsAdmin, agent.Device, "SELECT reference FROM tickets");
        Assert.DoesNotContain(api.Logs.All, line => new[] { reference, Simulator.Password, Simulator.Email, "Puesto ficticio", agent.Credential.Reveal() }.Any(line.Contains));
    }

    [Fact]
    public async Task Sin_plataforma_configurada_no_hay_envios_ni_encargos()
    {
        var agent = await NewAgentAsync();
        using var api = new TestApi(database: ApiConnection);

        Assert.Equal(202, (int)(await PostAsync(api, agent, Report(agent, 0, free: 2))).Status);

        Assert.Equal(("critical open 0", ""), (await IncidentsAsync(agent), await TicketsAsync(agent)));
        Assert.DoesNotContain(api.Logs.All, line => line.StartsWith("Kerass.Api.Tickets", StringComparison.Ordinal));
    }

    [Theory]
    [InlineData("OrganizationId", "")]
    [InlineData("OrganizationId", "VALOR-FICTICIO")]
    [InlineData("BaseAddress", "VALOR-FICTICIO")]
    [InlineData("Password", "")]
    [InlineData("CategoryId", "-3")]
    public async Task Una_configuracion_a_medias_impide_arrancar_y_dice_que_falta(string key, string value)
    {
        await using var itsm = await TestItsm.StartAsync();
        var settings = Settings(await NewAgentAsync(), itsm);
        settings[key] = value;
        using var api = new TestApi(database: ApiConnection, itsm: settings);

        var error = Assert.ThrowsAny<Exception>(() => api.NewClient());

        Assert.Contains($"Itsm:{key}", error.ToString());
        if (value != "") { Assert.DoesNotContain(value, error.ToString()); }
    }

    // --- Ayudas ---

    // Un proceso que envía: su propia sesión, su reloj y sus registros. Todo lo demás está en la base.
    private sealed class Sender : IDisposable
    {
        private readonly LeviairPlatform platform;
        private readonly TicketSender sender;

        public Sender(Agent agent, TestItsm itsm)
        {
            platform = new(itsm.Account, TimeSpan.FromSeconds(1));
            sender = new(new TicketQueue(AsApi, agent.Device.OrganizationId), platform, Clock, Logs.CreateLogger("Tickets"));
            // La hora de la base y la de este proceso pueden diferir un poco.
            Clock.Advance(TimeSpan.FromSeconds(2));
        }

        public TestClock Clock { get; } = new();
        public LogCapture Logs { get; } = new();
        public Task<bool> SendAsync() => sender.SendNextAsync(Stop);

        // Hasta que no quede nada. Con un tope, para que un error no deje la prueba en marcha para siempre.
        public async Task SendAllAsync()
        {
            var sent = 0;
            while (await SendAsync()) { Assert.InRange(++sent, 1, 50); }
        }

        public void Dispose() => platform.Dispose();
    }

    private static (TicketOutcome, string) Short(TicketAnswer answer) => (answer.Outcome, answer.Code);

    private static async Task<(string Title, string Description)> TextAsync(Agent agent) =>
        (await ReadAsync<string>(AsAdmin, agent.Device, "SELECT title FROM tickets"), await ReadAsync<string>(AsAdmin, agent.Device, "SELECT description FROM tickets"));

    private static Dictionary<string, string> Settings(Agent agent, TestItsm itsm) => new()
    {
        ["OrganizationId"] = agent.Device.OrganizationId.ToString(),
        ["BaseAddress"] = itsm.Account.Address.ToString(),
        ["Email"] = itsm.Account.Email,
        ["Password"] = itsm.Account.Password,
        ["CategoryId"] = "3",
    };

    private static TestApi NewApi(Agent agent, TestItsm itsm) => new(database: ApiConnection, itsm: Settings(agent, itsm));

    private static Task<Answer> PostAsync(TestApi api, Agent agent, byte[] report) => api.SendAsync(TestApi.Json(report), authorization: "Bearer " + agent.Credential.Reveal());

    private static async Task<string> CliAsync(Agent agent, params string[] args)
    {
        var (code, output, error) = await RunCliAsync(agent, args);
        Assert.Equal((AdminCli.Done, ""), (code, error));
        return output;
    }

    private static async Task<(int, string)> FailAsync(Agent agent, params string[] args)
    {
        var (code, _, error) = await RunCliAsync(agent, args);
        return (code, error.Trim());
    }

    private static async Task<(int Code, string Output, string Error)> RunCliAsync(Agent agent, string[] args)
    {
        using var output = new StringWriter { NewLine = "\n" };
        using var error = new StringWriter { NewLine = "\n" };
        var code = await new AdminCli(AsAdmin, output, error, false).RunAsync([.. args, "--organization", $"{agent.Device.OrganizationId}"], Stop);
        return (code, output.ToString(), error.ToString());
    }

    private static async Task WaitUntilAsync(Func<bool> condition, int seconds = 10)
    {
        for (var i = 0; i < seconds * 40 && !condition(); i++) { await Task.Delay(25, Stop); }
        Assert.True(condition());
    }
}
