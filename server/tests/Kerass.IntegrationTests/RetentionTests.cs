using Kerass.Admin;
using Kerass.Storage;
using Npgsql;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;
using static Kerass.IntegrationTests.TestIncidents;

namespace Kerass.IntegrationTests;

// Conservación de los datos (D-54): qué se puede borrar lo decide la base, y la limpieza solo lo pide.
public sealed class RetentionTests
{
    private const string Denied = PostgresErrorCodes.InsufficientPrivilege;
    // Antigüedad en días y si conserva el contenido, del más reciente al más antiguo.
    private const string Remaining = "SELECT coalesce(string_agg(concat((extract(epoch FROM now() - received_at) / 86400)::int, CASE WHEN body IS NULL THEN ' vacío' ELSE '' END), ', ' ORDER BY received_at DESC), '') FROM reports WHERE device_id = $1";
    private const string Cleanings = "SELECT count(*) FROM audit_log WHERE action = 'data.cleaned'";

    private static readonly DataRetention Retention = new(AsAdmin);

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    // --- Los plazos, en la base ---

    // Dentro de una transacción now() no avanza: permite probar el instante exacto. La cuenta de administración, sin la herramienta.
    [Theory]
    [InlineData("UPDATE reports SET body = NULL", "7 days", 0)]
    [InlineData("UPDATE reports SET body = NULL", "7 days 0.000001 seconds", 1)]
    [InlineData("DELETE FROM reports", "30 days", 0)]
    [InlineData("DELETE FROM reports", "30 days 0.000001 seconds", 1)]
    [InlineData("DELETE FROM audit_log", "1 year", 0)]
    [InlineData("DELETE FROM audit_log", "1 year 0.000001 seconds", 1)]
    public async Task La_base_respeta_el_instante_exacto(string order, string age, int changed)
    {
        var agent = await NewAgentAsync();
        await SavedAsync(agent, Report(agent, -5));
        await MakeExpendableAsync(agent.Device);
        await using var connection = await AsSuperuser.OpenConnectionAsync(Stop);
        await using var transaction = await connection.BeginTransactionAsync(Stop);
        await RunAsync($"UPDATE reports SET received_at = now() - interval '{age}' WHERE device_id = '{agent.Device.DeviceId}'");
        await RunAsync($"UPDATE audit_log SET occurred_at = now() - interval '{age}' WHERE organization_id = '{agent.Device.OrganizationId}' AND action = 'device.enrolled'");
        await RunAsync($"SET LOCAL ROLE kerass_admin; SELECT set_config('kerass.organization_id', '{agent.Device.OrganizationId}', true)");

        Assert.Equal(changed, await RunAsync(order));

        async Task<int> RunAsync(string sql)
        {
            await using var command = new NpgsqlCommand(sql, connection);
            return await command.ExecuteNonQueryAsync(Stop);
        }
    }

    [Fact]
    public async Task La_base_no_deja_borrar_el_ultimo_informe_aunque_sea_muy_antiguo()
    {
        var agent = await NewAgentAsync();
        await SaveAgedAsync(agent, 900);

        Assert.Equal(0, await RunAsync(AsAdmin, agent.Device, "UPDATE reports SET body = NULL"));
        Assert.Equal(0, await RunAsync(AsAdmin, agent.Device, "DELETE FROM reports"));
        Assert.Equal(new CleaningResult(0, 0, 0), await CleanAsync(agent));
        Assert.Equal("900", await RemainingAsync(agent));
    }

    [Fact]
    public async Task La_auditoria_reciente_sigue_siendo_inmutable()
    {
        var agent = await NewAgentAsync();

        Assert.Equal(0, await RunAsync(AsAdmin, agent.Device, "DELETE FROM audit_log"));
        Assert.Equal(Denied, await ErrorOfAsync(AsAdmin, agent.Device, "UPDATE audit_log SET occurred_at = '2000-01-01'"));
        Assert.Equal(Denied, await ErrorOfAsync(AsApi, agent.Device, "DELETE FROM audit_log"));
        Assert.Equal(Denied, await ErrorOfAsync(AsOwner, agent.Device, "DELETE FROM audit_log"));
    }

    // --- La limpieza ---

    [Fact]
    public async Task Vacia_a_los_7_dias_borra_a_los_30_y_repetirla_no_cambia_nada()
    {
        var agent = await NewAgentAsync();
        foreach (var days in new[] { 400, 31, 29, 8, 6, 1 }) { await SaveAgedAsync(agent, days); }
        Assert.Equal(new RetentionSummary(6, 6, 2, 2, 0), await Retention.SummarizeAsync(agent.Device.OrganizationId, Stop));
        Assert.Equal(0L, await ReadAsync<long>(AsAdmin, agent.Device, Cleanings));

        Assert.Equal(new CleaningResult(2, 2, 0), await CleanAsync(agent));

        Assert.Equal("1, 6, 8 vacío, 29 vacío", await RemainingAsync(agent));
        Assert.Equal(new CleaningResult(0, 0, 0), await CleanAsync(agent));
        // Solo se anota cuando cambia algo.
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, agent.Device, Cleanings));
        Assert.Equal(new RetentionSummary(4, 2, 0, 0, 0), await Retention.SummarizeAsync(agent.Device.OrganizationId, Stop));
    }

    [Fact]
    public async Task El_resumen_no_cuenta_el_ultimo_informe_como_vencido()
    {
        var agent = await NewAgentAsync();
        await SaveAgedAsync(agent, 900);

        Assert.Equal(new RetentionSummary(1, 1, 0, 0, 0), await Retention.SummarizeAsync(agent.Device.OrganizationId, Stop));
    }

    // El que fija el estado no siempre es el último recibido: uno atrasado puede llegar después.
    [Fact]
    public async Task Conserva_el_que_fija_el_ultimo_estado_y_no_el_ultimo_recibido()
    {
        var agent = await NewAgentAsync();
        await SaveAgedAsync(agent, 50, minutes: -10, free: 2);
        await SaveAgedAsync(agent, 40, minutes: -300);
        var before = await new ReportAdministration(AsAdmin).ListStatusAsync(agent.Device.OrganizationId, Stop);

        Assert.Equal(new CleaningResult(0, 1, 0), await CleanAsync(agent));

        Assert.Equal("50", await RemainingAsync(agent));
        Assert.Equal(before, await new ReportAdministration(AsAdmin).ListStatusAsync(agent.Device.OrganizationId, Stop));
        // Las incidencias se conservan.
        Assert.Equal("critical open 0", await IncidentsAsync(agent));
    }

    [Fact]
    public async Task No_toca_otra_organizacion_ni_mezcla_equipos()
    {
        var (mine, stranger) = (await NewAgentAsync(), await NewAgentAsync());
        var colleague = await NewAgentAsync(mine.Device.OrganizationId);
        foreach (var agent in new[] { mine, colleague, stranger }) { foreach (var days in new[] { 60, 45, 10 }) { await SaveAgedAsync(agent, days); } }

        Assert.Equal(new CleaningResult(0, 4, 0), await CleanAsync(mine));

        Assert.Equal(("10", "10", "10, 45, 60"), (await RemainingAsync(mine), await RemainingAsync(colleague), await RemainingAsync(stranger)));
        Assert.Equal(0L, await ReadAsync<long>(AsAdmin, stranger.Device, Cleanings));
    }

    [Fact]
    public async Task Conserva_equipos_credenciales_incidencias_tickets_y_auditoria_reciente()
    {
        var agent = await WithTicketAsync();
        await AgeAsync(agent, 60);
        await SavedAsync(agent, Report(agent, 5, free: 2));
        await RunAsync(AsSuperuser, null, "UPDATE audit_log SET occurred_at = now() - interval '2 years' WHERE organization_id = $1 AND action = 'device.enrolled'", agent.Device.OrganizationId);
        await RunAsync(AsSuperuser, null, "UPDATE incidents SET opened_at = now() - interval '2 years' WHERE organization_id = $1", agent.Device.OrganizationId);

        Assert.Equal(new CleaningResult(0, 1, 1), await CleanAsync(agent));

        Assert.Equal(("critical open 0", "pending 0"), (await IncidentsAsync(agent), await TicketsAsync(agent)));
        Assert.Equal(agent.Device, await AuthenticateAsync(agent.Credential.Hash()));
        Assert.Equal("code.issued,data.cleaned,itsm.resumed", await ReadAsync<string>(AsAdmin, agent.Device, "SELECT string_agg(action, ',' ORDER BY action) FROM audit_log"));
    }

    // --- Interrupciones y simultaneidad ---

    // Falla al llegar a un informe concreto: su tanda se deshace entera y las anteriores quedan hechas.
    [Fact]
    public async Task Si_se_interrumpe_no_queda_nada_a_medias_y_repetirla_termina()
    {
        var agent = await NewAgentAsync();
        for (var days = 41; days <= 50; days++) { await SaveAgedAsync(agent, days); }
        await SaveAgedAsync(agent, 1);
        var name = $"fallo_{Guid.NewGuid():N}";
        await RunAsync(AsOwner, null,
            $"""
            CREATE FUNCTION {name}() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN
                IF OLD.device_id = '{agent.Device.DeviceId}' AND (SELECT count(*) FROM reports WHERE device_id = OLD.device_id) <= 5 THEN RAISE EXCEPTION 'corte'; END IF;
                RETURN OLD; END $$;
            CREATE TRIGGER {name} BEFORE DELETE ON reports FOR EACH ROW EXECUTE FUNCTION {name}();
            """);
        try { await Assert.ThrowsAsync<PostgresException>(() => new DataRetention(AsAdmin, batch: 3).CleanAsync(agent.Device.OrganizationId, Stop)); }
        finally { await RunAsync(AsOwner, null, $"DROP TRIGGER {name} ON reports; DROP FUNCTION {name}()"); }

        // De once, dos tandas de tres. La tercera, deshecha.
        Assert.Equal(5L, await ReadAsync<long>(AsAdmin, agent.Device, "SELECT count(*) FROM reports"));
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, agent.Device, Cleanings));

        Assert.Equal(new CleaningResult(0, 4, 0), await new DataRetention(AsAdmin, batch: 3).CleanAsync(agent.Device.OrganizationId, Stop));
        Assert.Equal("1", await RemainingAsync(agent));
    }

    [Fact]
    public async Task Si_no_se_puede_anotar_en_la_auditoria_no_se_borra_nada()
    {
        var agent = await NewAgentAsync();
        foreach (var days in new[] { 40, 1 }) { await SaveAgedAsync(agent, days); }

        await RunAsync(AsOwner, null, $"ALTER TABLE audit_log ADD CONSTRAINT fallo_de_limpieza CHECK (organization_id <> '{agent.Device.OrganizationId}') NOT VALID");
        try { Assert.Equal(PostgresErrorCodes.CheckViolation, (await Assert.ThrowsAsync<PostgresException>(() => CleanAsync(agent))).SqlState); }
        finally { await RunAsync(AsOwner, null, "ALTER TABLE audit_log DROP CONSTRAINT fallo_de_limpieza"); }

        Assert.Equal("1, 40", await RemainingAsync(agent));
    }

    // El informe nuevo todavía no está confirmado: para la limpieza, el último sigue siendo el anterior.
    [Fact]
    public async Task Si_llega_un_informe_a_la_vez_no_se_pierde_ni_el_anterior_ni_el_nuevo()
    {
        var agent = await NewAgentAsync();
        foreach (var days in new[] { 60, 50 }) { await SaveAgedAsync(agent, days); }
        var next = Guid.NewGuid();

        await using (var connection = await AsApi.OpenConnectionAsync(Stop))
        await using (var transaction = await connection.BeginTransactionAsync(Stop))
        {
            await using var save = new NpgsqlCommand(
                $"""
                SELECT set_config('kerass.organization_id', '{agent.Device.OrganizationId}', true), set_config('kerass.device_id', '{agent.Device.DeviceId}', true);
                INSERT INTO reports (organization_id, device_id, report_id, content_hash, schema_version, collected_at, overall_status, body)
                    VALUES ('{agent.Device.OrganizationId}', '{agent.Device.DeviceId}', '{next}', sha256('x'), '1.0', now(), 'ok', '{"{}"}');
                UPDATE device_status SET last_report_id = '{next}', last_effective_at = now();
                """, connection);
            await save.ExecuteNonQueryAsync(Stop);

            Assert.Equal(new CleaningResult(0, 1, 0), await CleanAsync(agent));
            Assert.Equal("50", await RemainingAsync(agent));
            await transaction.CommitAsync(Stop);
        }

        Assert.Equal("0, 50", await RemainingAsync(agent));
        Assert.Equal(new CleaningResult(0, 1, 0), await CleanAsync(agent));
        Assert.Equal("0", await RemainingAsync(agent));
    }

    [Fact]
    public async Task Con_informes_llegando_y_dos_limpiezas_a_la_vez_no_se_pierde_ninguno_reciente()
    {
        var agent = await NewAgentAsync();
        for (var days = 31; days <= 60; days++) { await SaveAgedAsync(agent, days); }
        var small = new DataRetention(AsAdmin, batch: 2);

        var arriving = Task.Run(async () => { for (var i = 1; i <= 30; i++) { await SavedAsync(agent, Report(agent, i)); } }, Stop);
        await Task.WhenAll(arriving, Task.Run(() => small.CleanAsync(agent.Device.OrganizationId, Stop), Stop), Task.Run(() => small.CleanAsync(agent.Device.OrganizationId, Stop), Stop));
        await CleanAsync(agent);

        Assert.Equal((30L, 30L), (await ReadAsync<long>(AsAdmin, agent.Device, "SELECT count(*) FROM reports"), await ReadAsync<long>(AsAdmin, agent.Device, "SELECT count(body) FROM reports WHERE received_at > now() - interval '1 day'")));
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, agent.Device, "SELECT count(*) FROM reports r JOIN device_status s ON s.last_report_id = r.report_id AND r.body IS NOT NULL"));
    }

    // --- La herramienta ---

    [Fact]
    public async Task La_herramienta_muestra_y_limpia_la_organizacion_indicada()
    {
        var agent = await NewAgentAsync();
        foreach (var days in new[] { 40, 10, 1 }) { await SaveAgedAsync(agent, days); }
        var organization = agent.Device.OrganizationId.ToString();

        var row = (await OkAsync("data", "status")).Split('\n').Single(line => line.StartsWith(organization, StringComparison.Ordinal));
        Assert.Equal("3 3 1 1 0", string.Join(' ', row.Split(' ', StringSplitOptions.RemoveEmptyEntries).Skip(1)));
        Assert.Equal($"{organization}: 1 informes vaciados, 1 borrados y 0 entradas de auditoría borradas.\nLimpieza terminada.\n", await OkAsync("data", "clean", "--organization", organization));
        Assert.Contains("data.cleaned", await OkAsync("audit", "list", "--organization", organization));
    }

    [Fact]
    public async Task Limpiar_una_organizacion_que_no_existe_se_rechaza()
    {
        var (code, output, error) = await RunCliAsync("data", "clean", "--organization", Guid.NewGuid().ToString());

        Assert.Equal((AdminCli.Rejected, "", "No existe esa organización.\n"), (code, output, error));
    }

    // --- Ayudas ---

    // Lo deja antiguo y sin ser el último: desde ese momento solo lo protegen el aislamiento y los permisos.
    internal static async Task MakeExpendableAsync(DeviceIdentity device)
    {
        await RunAsync(AsSuperuser, null, "UPDATE reports SET received_at = now() - interval '2 years' WHERE device_id = $1", device.DeviceId);
        await RunAsync(AsSuperuser, null, "UPDATE device_status SET last_report_id = gen_random_uuid() WHERE device_id = $1", device.DeviceId);
    }

    // Guarda un informe por el camino real y después le pone una fecha de recepción antigua.
    private static async Task SaveAgedAsync(Agent agent, int days, int? minutes = null, int free = 50)
    {
        // Cuanto más antiguo se recibió, antes se midió. La hora del equipo no puede ser muy antigua o se tomaría por falsa.
        await SavedAsync(agent, Report(agent, minutes ?? -days, free));
        await AgeAsync(agent, days);
    }

    private static Task<int> AgeAsync(Agent agent, int days) =>
        RunAsync(AsSuperuser, null, "UPDATE reports SET received_at = now() - make_interval(days => $2) WHERE device_id = $1 AND received_at > now() - interval '1 hour'", agent.Device.DeviceId, days);

    private static Task<CleaningResult> CleanAsync(Agent agent) => Retention.CleanAsync(agent.Device.OrganizationId, Stop);

    private static Task<string> RemainingAsync(Agent agent) => ReadAsync<string>(AsAdmin, agent.Device, Remaining, agent.Device.DeviceId);

    private static async Task<string> OkAsync(params string[] args)
    {
        var (code, output, error) = await RunCliAsync(args);
        Assert.Equal((AdminCli.Done, ""), (code, error));
        return output;
    }

    private static async Task<(int Code, string Output, string Error)> RunCliAsync(params string[] args)
    {
        using var output = new StringWriter { NewLine = "\n" };
        using var error = new StringWriter { NewLine = "\n" };
        var code = await new AdminCli(AsAdmin, output, error, outputIsRedirected: true).RunAsync(args, Stop);
        return (code, output.ToString(), error.ToString());
    }
}
