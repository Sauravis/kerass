using Kerass.Storage;
using Npgsql;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;
using static Kerass.IntegrationTests.TestIncidents;

namespace Kerass.IntegrationTests;

// Seguimiento de incidencias y creación de encargos, en PostgreSQL real (entrega A de 3B.1).
public sealed class IncidentTests
{
    private const string Denied = PostgresErrorCodes.InsufficientPrivilege;

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    // --- Apertura y cierre ---

    [Fact]
    public async Task Se_cierra_con_dos_informes_correctos_seguidos()
    {
        var agent = await NewAgentAsync();

        await SavedAsync(agent, Report(agent, -60, free: 2));
        await SavedAsync(agent, Report(agent, -50, free: 2));
        Assert.Equal("critical open 0", await IncidentsAsync(agent));
        await SavedAsync(agent, Report(agent, -40));
        Assert.Equal("critical open 1", await IncidentsAsync(agent));
        await SavedAsync(agent, Report(agent, -30));
        Assert.Equal("critical reports 2", await IncidentsAsync(agent));

        // Si reaparece, es otra incidencia con otro ticket.
        await SavedAsync(agent, Report(agent, -20, free: 2));
        Assert.Equal("critical reports 2, critical open 0", await IncidentsAsync(agent));
        Assert.Equal("cancelled 0, pending 0", await TicketsAsync(agent));
    }

    // Correcto, algo que rompe la racha, correcto: no son dos seguidos.
    [Theory]
    [InlineData(false, 50)]
    [InlineData(true, 8)]
    public async Task Lo_que_no_se_mide_o_vuelve_a_fallar_rompe_la_racha(bool measured, int free)
    {
        var agent = await NewAgentAsync();
        await SavedAsync(agent, Report(agent, -60, free: 2));

        await SavedAsync(agent, Report(agent, -50));
        await SavedAsync(agent, Report(agent, -40, free, measured));
        await SavedAsync(agent, Report(agent, -30));

        Assert.EndsWith(" open 1", await IncidentsAsync(agent));
    }

    [Fact]
    public async Task Muchos_informes_sin_medir_o_sin_ese_objeto_nunca_cierran()
    {
        var agent = await NewAgentAsync();
        await SavedAsync(agent, Report(agent, -60, free: 2));

        for (var i = 0; i < 5; i++)
        {
            await SavedAsync(agent, Report(agent, -50 + i, measured: false));
            await SavedAsync(agent, Report(agent, -40 + i, target: "D:"));
        }

        Assert.Equal("critical open 0", await IncidentsAsync(agent));
    }

    [Fact]
    public async Task Los_informes_atrasados_se_guardan_y_no_cambian_nada()
    {
        var agent = await NewAgentAsync();
        await SavedAsync(agent, Report(agent, -10, free: 2));

        for (var i = 0; i < 3; i++) { await SavedAsync(agent, Report(agent, -60 + i)); }
        Assert.Equal("critical open 0", await IncidentsAsync(agent));
        await SavedAsync(agent, Report(agent, -5));
        await SavedAsync(agent, Report(agent, -4));
        // Tampoco reabren algo ya resuelto.
        await SavedAsync(agent, Report(agent, -30, free: 2));

        Assert.Equal("critical reports 2", await IncidentsAsync(agent));
        Assert.Equal(7L, await ReadAsync<long>(AsAdmin, agent.Device, "SELECT count(*) FROM reports"));
    }

    // Con la fecha del equipo, el informe de 2035 sería "el último" durante años.
    [Fact]
    public async Task Un_reloj_adelantado_no_bloquea_los_informes_siguientes()
    {
        var agent = await NewAgentAsync();
        await SavedAsync(agent, Report(agent, 5_000_000, free: 2));
        Assert.True(await ReadAsync<bool>(AsAdmin, agent.Device, "SELECT last_effective_at < now() + interval '1 minute' FROM device_status"));

        await SavedAsync(agent, Report(agent, 1));
        await SavedAsync(agent, Report(agent, 2));

        Assert.Equal("critical reports 2", await IncidentsAsync(agent));
    }

    [Fact]
    public async Task Reenviar_un_informe_no_cuenta_dos_veces()
    {
        var agent = await NewAgentAsync();
        await SavedAsync(agent, Report(agent, -60, free: 2));
        var healthy = Report(agent, -50);

        await SavedAsync(agent, healthy);
        Assert.Equal(SaveResult.AlreadySaved, await SaveAsync(agent, healthy));
        Assert.Equal(SaveResult.Conflict, await SaveAsync(agent, [.. healthy, (byte)' ']));

        Assert.Equal("critical open 1", await IncidentsAsync(agent));
    }

    // --- Encargos ---

    [Fact]
    public async Task Solo_lo_critico_crea_un_encargo_y_un_aviso_que_empeora_tambien()
    {
        var agent = await NewAgentAsync();

        await SavedAsync(agent, Report(agent, -60, free: 8));
        Assert.Equal("", await TicketsAsync(agent));
        await SavedAsync(agent, Report(agent, -50, free: 2));
        await SavedAsync(agent, Report(agent, -40, free: 8));
        await SavedAsync(agent, Report(agent, -30, free: 2));

        Assert.Equal("critical open 0", await IncidentsAsync(agent));
        Assert.Equal("pending 0", await TicketsAsync(agent));
    }

    [Fact]
    public async Task Sin_plataforma_hay_incidencias_y_al_activarla_se_crea_el_encargo_de_lo_que_continua()
    {
        var agent = await NewAgentAsync();
        await SavedAsync(agent, Report(agent, -60, free: 2), tickets: false);
        Assert.Equal(("critical open 0", ""), (await IncidentsAsync(agent), await TicketsAsync(agent)));

        await SavedAsync(agent, Report(agent, -50, free: 2));

        Assert.Equal(("critical open 0", "pending 0"), (await IncidentsAsync(agent), await TicketsAsync(agent)));
    }

    [Fact]
    public async Task La_plataforma_de_una_organizacion_no_recibe_encargos_de_otra()
    {
        var agent = await NewAgentAsync();
        var report = Report(agent, 0, free: 2);

        await new ReportStore(AsApi, Guid.NewGuid()).SaveAsync(agent.Credential.Hash(), report, new Kerass.Core.ReportValidator().Validate(report), Stop);

        Assert.Equal(("critical open 0", ""), (await IncidentsAsync(agent), await TicketsAsync(agent)));
    }

    [Fact]
    public async Task El_encargo_solo_contiene_lo_necesario()
    {
        var agent = await WithTicketAsync();

        var text = await ReadAsync<string>(AsAdmin, agent.Device, "SELECT title || E'\\n' || description FROM tickets");

        Assert.Matches(@"^\[KERASS-[0-9A-Z]{12}\] Crítico: queda muy poco espacio en C: en Puesto ficticio\n", text);
        var ids = await ReadAsync<string>(AsAdmin, agent.Device,
            "SELECT concat_ws('|', t.id, t.incident_id, t.organization_id, t.device_id, (SELECT report_id FROM reports)) FROM tickets t");
        Assert.All([.. ids.Split('|'), agent.Installation.ToString(), agent.Credential.Reveal(), "free_", "powershell", "windows-11"], secret => Assert.DoesNotContain(secret, text));
    }

    // --- Atomicidad ---

    // Una restricción temporal hace fallar justo ese paso, y solo para este equipo.
    [Theory]
    [InlineData("incidents", "device_id")]
    [InlineData("tickets", "device_id")]
    [InlineData("device_status", "last_report_id IS NULL OR device_id")]
    public async Task Si_falla_un_paso_no_se_guarda_ni_el_informe(string table, string column)
    {
        var agent = await NewAgentAsync();
        var report = Report(agent, -60, free: 2);

        await RunAsync(AsOwner, null, $"ALTER TABLE {table} ADD CONSTRAINT fallo_de_prueba CHECK ({column} IS DISTINCT FROM '{agent.Device.DeviceId}') NOT VALID");
        try { Assert.Equal(PostgresErrorCodes.CheckViolation, (await Assert.ThrowsAsync<PostgresException>(() => SaveAsync(agent, report))).SqlState); }
        finally { await RunAsync(AsOwner, null, $"ALTER TABLE {table} DROP CONSTRAINT fallo_de_prueba"); }

        foreach (var empty in new[] { "reports", "incidents", "tickets", "device_status" }) { Assert.Equal(0L, await ReadAsync<long>(AsAdmin, agent.Device, $"SELECT count(*) FROM {empty}")); }
        // Repetirlo lo guarda todo.
        await SavedAsync(agent, report);
        Assert.Equal(("critical open 0", "pending 0"), (await IncidentsAsync(agent), await TicketsAsync(agent)));
    }

    // --- Concurrencia ---

    [Fact]
    public async Task Veinte_informes_simultaneos_dejan_una_incidencia_y_un_encargo()
    {
        await using var wide = NpgsqlDataSource.Create(Connect("kerass_api", "prueba-api", pool: 10));
        var agent = await NewAgentAsync();
        var reports = Enumerable.Range(0, 20).Select(i => Report(agent, -60 + i, free: 2)).ToArray();

        var results = await Task.WhenAll(reports.Select(report => Task.Run(() => SaveAsync(agent, report, account: wide), Stop)));

        Assert.All(results, result => Assert.Equal(SaveResult.Saved, result));
        Assert.Equal(("critical open 0", "pending 0"), (await IncidentsAsync(agent), await TicketsAsync(agent)));
    }

    [Fact]
    public async Task Veinte_informes_correctos_simultaneos_cierran_una_sola_vez()
    {
        await using var wide = NpgsqlDataSource.Create(Connect("kerass_api", "prueba-api", pool: 10));
        var agent = await NewAgentAsync();
        await SavedAsync(agent, Report(agent, -60, free: 2));
        // La misma hora para todos: ninguno llega atrasado.
        var reports = Enumerable.Range(0, 20).Select(_ => Report(agent, 1_000)).ToArray();

        await Task.WhenAll(reports.Select(report => Task.Run(() => SaveAsync(agent, report, account: wide), Stop)));

        Assert.Equal(("critical reports 2", "cancelled 0"), (await IncidentsAsync(agent), await TicketsAsync(agent)));
    }

    // Informes y cierres a mano a la vez: nada se bloquea y nunca hay dos abiertas.
    [Fact]
    public async Task Cerrar_a_mano_mientras_llegan_informes_no_se_cruza()
    {
        await using var wide = NpgsqlDataSource.Create(Connect("kerass_api", "prueba-api", pool: 5));
        var agent = await WithTicketAsync();
        var administration = new IncidentAdministration(AsAdmin);

        var reports = Enumerable.Range(1, 20).Select(_ => Task.Run(() => SaveAsync(agent, Report(agent, 1_000, free: 2), account: wide), Stop));
        var closing = Task.Run(async () =>
        {
            for (var i = 0; i < 10; i++)
            {
                foreach (var incident in (await administration.ListIncidentsAsync(agent.Device.OrganizationId, 1, Stop)).Where(item => item.ResolvedBy is null))
                {
                    await administration.CloseIncidentAsync(agent.Device.OrganizationId, incident.Id, Stop);
                }
            }
        }, Stop);
        Assert.All(await Task.WhenAll(reports), result => Assert.Equal(SaveResult.Saved, result));
        await closing;

        Assert.InRange((await IncidentsAsync(agent)).Split(", ").Count(item => item.Contains("open")), 0, 1);
    }

    // --- Aislamiento ---

    [Fact]
    public async Task Cada_equipo_y_cada_organizacion_ven_solo_lo_suyo()
    {
        var mine = await WithTicketAsync();
        var colleague = await WithTicketAsync(mine.Device.OrganizationId);
        var stranger = await WithTicketAsync();

        foreach (var table in new[] { "incidents", "tickets", "device_status" })
        {
            Assert.Equal([mine.Device.DeviceId], await ReadAsync<Guid[]>(AsApi, mine.Device, $"SELECT array_agg(device_id) FROM {table}"));
            Assert.Equal(2L, await ReadAsync<long>(AsAdmin, mine.Device, $"SELECT count(*) FROM {table}"));
            Assert.Equal([stranger.Device.DeviceId], await ReadAsync<Guid[]>(AsAdmin, stranger.Device, $"SELECT array_agg(device_id) FROM {table}"));
        }
        // Un equipo no puede escribir en nombre de otro.
        foreach (var other in new[] { colleague.Device, stranger.Device })
        {
            Assert.Equal(Denied, await ErrorOfAsync(AsApi, mine.Device,
                "INSERT INTO incidents (organization_id, device_id, rule, target, severity, opened_at, last_seen_at) VALUES ($1, $2, 'x', 'x', 'critical', now(), now())", other.OrganizationId, other.DeviceId));
            Assert.Equal(0, await RunAsync(AsApi, mine.Device, "UPDATE incidents SET severity = 'warning' WHERE device_id = $1", other.DeviceId));
            Assert.Equal(0, await RunAsync(AsApi, mine.Device, "UPDATE tickets SET state = 'cancelled' WHERE device_id = $1", other.DeviceId));
        }
        var administration = new IncidentAdministration(AsAdmin);
        var incident = Assert.Single(await administration.ListIncidentsAsync(stranger.Device.OrganizationId, 10, Stop));
        await Assert.ThrowsAsync<NotFoundException>(() => administration.CloseIncidentAsync(mine.Device.OrganizationId, incident.Id, Stop));
    }

    [Theory]
    [InlineData("kerass_api", "DELETE FROM incidents")]
    [InlineData("kerass_api", "DELETE FROM tickets")]
    [InlineData("kerass_api", "UPDATE incidents SET rule = 'x'")]
    [InlineData("kerass_api", "UPDATE incidents SET resolved_at = now(), resolved_by = 'admin'")]
    [InlineData("kerass_api", "UPDATE tickets SET title = 'x'")]
    [InlineData("kerass_api", "INSERT INTO itsm_status (organization_id) VALUES (current_organization())")]
    [InlineData("kerass_admin", "DELETE FROM incidents")]
    [InlineData("kerass_admin", "UPDATE incidents SET severity = 'warning'")]
    [InlineData("kerass_admin", "UPDATE incidents SET resolved_at = now(), resolved_by = 'reports'")]
    [InlineData("kerass_admin", "UPDATE tickets SET title = 'x'")]
    [InlineData("kerass_admin", "UPDATE tickets SET state = 'sending'")]
    [InlineData("kerass_admin", "UPDATE tickets SET next_attempt_at = now()")]
    [InlineData("kerass_admin", "INSERT INTO tickets (title) VALUES ('x')")]
    public async Task Cada_cuenta_solo_puede_lo_suyo(string account, string sql)
    {
        var agent = await WithTicketAsync();
        await RunAsync(AsApi, null, "SELECT 1");

        Assert.Equal(Denied, await ErrorOfAsync(account == "kerass_api" ? AsApi : AsAdmin, agent.Device, sql));
    }

    // Aunque el programa se equivoque, la base no admite dos abiertas del mismo problema ni dos encargos de una incidencia.
    [Fact]
    public async Task La_base_tambien_impide_los_duplicados()
    {
        var agent = await WithTicketAsync();

        Assert.Equal(PostgresErrorCodes.UniqueViolation, await ErrorOfAsync(AsApi, agent.Device,
            "INSERT INTO incidents (organization_id, device_id, rule, target, severity, opened_at, last_seen_at) SELECT organization_id, device_id, rule, target, severity, now(), now() FROM incidents"));
        Assert.Equal(PostgresErrorCodes.UniqueViolation, await ErrorOfAsync(AsApi, agent.Device,
            "INSERT INTO tickets (organization_id, device_id, incident_id, reference, title, description) SELECT organization_id, device_id, incident_id, $1, title, description FROM tickets", "KERASS-000000000000"));
    }

    [Fact]
    public async Task Lo_cerrado_no_se_reabre()
    {
        var agent = await WithTicketAsync();
        await RunAsync(AsAdmin, agent.Device, "UPDATE incidents SET resolved_at = now(), resolved_by = 'admin'");

        Assert.Equal(0, await RunAsync(AsApi, agent.Device, "UPDATE incidents SET resolved_at = NULL, resolved_by = NULL"));
        Assert.Equal(0, await RunAsync(AsAdmin, agent.Device, "UPDATE incidents SET resolved_at = now(), resolved_by = 'admin'"));
    }
}
