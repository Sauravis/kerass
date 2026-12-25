using Kerass.Core;
using Kerass.Storage;
using Npgsql;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;

namespace Kerass.IntegrationTests;

// Aislamiento entre organizaciones y equipos. Las consultas no filtran a propósito: quien protege es la base de datos.
public sealed class IsolationTests
{
    private const string Denied = PostgresErrorCodes.InsufficientPrivilege;
    private const string AddReport =
        "INSERT INTO reports (organization_id, device_id, report_id, content_hash, schema_version, collected_at, overall_status, body) " +
        "VALUES ($1, $2, gen_random_uuid(), sha256('x'), '1.0', now(), 'ok', '{}')";

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    [Fact]
    public async Task La_API_solo_ve_su_equipo_y_sus_informes_aunque_la_consulta_no_filtre()
    {
        var mine = await DeviceWithReportAsync();
        var colleague = await DeviceWithReportAsync(mine.OrganizationId);
        var stranger = await DeviceWithReportAsync();

        foreach (var device in new[] { mine, colleague, stranger })
        {
            Assert.Equal([device.DeviceId], await ReadAsync<Guid[]>(AsApi, device, "SELECT array_agg(id) FROM devices"));
            Assert.Equal([device.DeviceId], await ReadAsync<Guid[]>(AsApi, device, "SELECT array_agg(device_id) FROM reports"));
        }
    }

    [Fact]
    public async Task Sin_indicar_quien_pregunta_nadie_ve_nada()
    {
        await DeviceWithReportAsync();

        foreach (var table in new[] { "devices", "reports", "device_status", "incidents", "tickets", "itsm_status", "ticket_releases" }) { Assert.Equal(0L, await ReadAsync<long>(AsApi, null, $"SELECT count(*) FROM {table}")); }
        // La administración sí puede listar las organizaciones (D-43): es lo único que ve sin indicar una.
        foreach (var table in new[] { "organizations", "devices", "reports", "enrollment_codes", "agent_credentials", "audit_log", "device_status", "incidents", "tickets", "itsm_status", "ticket_releases" })
        {
            if (table != "organizations") { Assert.Equal(0L, await ReadAsync<long>(AsAdmin, null, $"SELECT count(*) FROM {table}")); }
            // Tampoco la propietaria de las tablas.
            Assert.Equal(0L, await ReadAsync<long>(AsOwner, null, $"SELECT count(*) FROM {table}"));
        }
        Assert.Equal(Denied, await ErrorOfAsync(AsApi, null, AddReport, Guid.NewGuid(), Guid.NewGuid()));
    }

    [Fact]
    public async Task Mezclar_organizacion_y_equipo_no_da_acceso()
    {
        var mine = await DeviceWithReportAsync();
        var stranger = await DeviceWithReportAsync();
        var mixed = new DeviceIdentity(mine.OrganizationId, stranger.DeviceId);

        Assert.Equal(0L, await ReadAsync<long>(AsApi, mixed, "SELECT count(*) FROM devices"));
        Assert.Equal(0L, await ReadAsync<long>(AsApi, mixed, "SELECT count(*) FROM reports"));
        // La clave foránea incluye la organización: el informe no puede apuntar a un equipo de otra.
        Assert.Equal(PostgresErrorCodes.ForeignKeyViolation, await ErrorOfAsync(AsApi, mixed, AddReport, mixed.OrganizationId, mixed.DeviceId));
    }

    [Fact]
    public async Task La_API_no_puede_anadir_informes_a_otro_equipo_ni_a_otra_organizacion()
    {
        var mine = await NewDeviceAsync();
        var colleague = await NewDeviceAsync(mine.OrganizationId);
        var stranger = await NewDeviceAsync();

        Assert.Equal(Denied, await ErrorOfAsync(AsApi, mine, AddReport, colleague.OrganizationId, colleague.DeviceId));
        Assert.Equal(Denied, await ErrorOfAsync(AsApi, mine, AddReport, stranger.OrganizationId, stranger.DeviceId));
        Assert.Null(await ErrorOfAsync(AsApi, mine, AddReport, mine.OrganizationId, mine.DeviceId));
    }

    // Una sola conexión: la segunda consulta usa obligatoriamente la misma que la primera.
    [Fact]
    public async Task Reutilizar_una_conexion_no_arrastra_al_equipo_anterior()
    {
        await using var single = NpgsqlDataSource.Create(Connect("kerass_api", "prueba-api", pool: 1));
        var (firstAgent, secondAgent) = (await NewAgentAsync(), await NewAgentAsync());
        var (first, second) = (firstAgent.Device, secondAgent.Device);
        var process = await ReadAsync<int>(single, null, "SELECT pg_backend_pid()");

        await SaveAsync(single, firstAgent);
        Assert.Equal(0L, await ReadAsync<long>(single, null, "SELECT count(*) FROM reports"));
        // También después de una transacción que falla a medias.
        Assert.Equal(Denied, await ErrorOfAsync(single, first, AddReport, second.OrganizationId, second.DeviceId));
        Assert.Equal(0L, await ReadAsync<long>(single, null, "SELECT count(*) FROM reports"));
        await SaveAsync(single, secondAgent);
        Assert.Equal([second.DeviceId], await ReadAsync<Guid[]>(single, second, "SELECT array_agg(device_id) FROM reports"));

        Assert.Equal(process, await ReadAsync<int>(single, null, "SELECT pg_backend_pid()"));
    }

    [Theory]
    [InlineData("UPDATE reports SET overall_status = 'ok'")]
    [InlineData("DELETE FROM reports")]
    [InlineData("UPDATE reports SET body = NULL")]
    [InlineData("DELETE FROM device_status")]
    [InlineData("DELETE FROM incidents")]
    [InlineData("DELETE FROM tickets")]
    [InlineData("TRUNCATE reports")]
    [InlineData("UPDATE devices SET alias = 'x'")]
    [InlineData("DELETE FROM devices")]
    [InlineData("SELECT * FROM organizations")]
    [InlineData("SELECT * FROM schema_migrations")]
    [InlineData("SELECT count(*) FROM enrollment_codes")]
    [InlineData("SELECT count(*) FROM agent_credentials")]
    [InlineData("SELECT count(*) FROM audit_log")]
    [InlineData("INSERT INTO agent_credentials (secret_hash) VALUES (sha256('x'))")]
    [InlineData("UPDATE agent_credentials SET revoked_at = NULL")]
    [InlineData("UPDATE enrollment_codes SET used_at = NULL")]
    [InlineData("INSERT INTO audit_log (action) VALUES ('device.enrolled')")]
    [InlineData("DELETE FROM audit_log")]
    [InlineData("SELECT presented_hash()")]
    [InlineData("INSERT INTO reports (received_at) VALUES (now())")]
    [InlineData("CREATE TABLE intrusa (id int)")]
    [InlineData("CREATE TEMP TABLE intrusa (id int)")]
    [InlineData("ALTER TABLE reports DISABLE ROW LEVEL SECURITY")]
    [InlineData("ALTER TABLE reports ADD COLUMN intrusa int")]
    [InlineData("DROP TABLE reports")]
    [InlineData("DROP POLICY api_read ON reports")]
    [InlineData("SET ROLE kerass_owner")]
    [InlineData("SET ROLE kerass_admin")]
    [InlineData("ALTER ROLE kerass_api BYPASSRLS")]
    [InlineData("SET LOCAL row_security = off; SELECT * FROM reports")]
    [InlineData("SELECT pg_read_file('/etc/passwd')")]
    public async Task La_API_no_puede(string sql)
    {
        var device = await DeviceWithReportAsync();

        Assert.Equal(Denied, await ErrorOfAsync(AsApi, device, sql));
    }

    [Fact]
    public async Task La_administracion_solo_alcanza_la_organizacion_indicada()
    {
        var mine = await DeviceWithReportAsync();
        var stranger = await DeviceWithReportAsync();

        // Antiguo, para que solo lo proteja el aislamiento.
        await RetentionTests.MakeExpendableAsync(stranger);

        // Las organizaciones se pueden listar, pero solo se cambia la indicada.
        Assert.Equal(1, await RunAsync(AsAdmin, mine, "UPDATE organizations SET name = 'Renombrada'"));
        Assert.Equal("Ficticia", await ReadAsync<string>(AsAdmin, null, "SELECT name FROM organizations WHERE id = $1", stranger.OrganizationId));
        Assert.Equal([mine.DeviceId], await ReadAsync<Guid[]>(AsAdmin, mine, "SELECT array_agg(id) FROM devices"));
        Assert.Equal(Denied, await ErrorOfAsync(AsAdmin, mine, "INSERT INTO organizations (name) VALUES ('Otra')"));
        Assert.Equal(Denied, await ErrorOfAsync(AsAdmin, mine, "INSERT INTO devices (organization_id, alias) VALUES ($1, 'x')", stranger.OrganizationId));
        Assert.Equal(0, await RunAsync(AsAdmin, mine, "DELETE FROM reports WHERE device_id = $1", stranger.DeviceId));
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, stranger, "SELECT count(*) FROM reports"));
    }

    [Fact]
    public async Task La_administracion_no_puede_cambiar_un_informe_ni_vaciar_uno_reciente()
    {
        var device = await DeviceWithReportAsync();

        Assert.Equal(0, await RunAsync(AsAdmin, device, "UPDATE reports SET body = NULL"));
        Assert.Equal(Denied, await ErrorOfAsync(AsAdmin, device, "UPDATE reports SET overall_status = 'ok'"));

        // Ni siquiera uno que ya ha superado su plazo: solo se puede vaciar. Los plazos, en RetentionTests.
        await RetentionTests.MakeExpendableAsync(device);
        Assert.Equal(Denied, await ErrorOfAsync(AsAdmin, device, "UPDATE reports SET body = '{\"cambiado\": true}'"));
        Assert.Equal(1, await RunAsync(AsAdmin, device, "UPDATE reports SET body = NULL"));
    }

    // Revisa todas las tablas y cuentas, también las que se añadan más adelante.
    [Fact]
    public async Task Todas_las_tablas_tienen_seguridad_por_filas_y_ninguna_cuenta_puede_saltarsela()
    {
        Assert.Equal(["agent_credentials", "audit_log", "device_status", "devices", "enrollment_codes", "incidents", "itsm_status", "organizations", "reports", "ticket_releases", "tickets"], await ReadAsync<string[]>(AsOwner, null,
            "SELECT array_agg(relname::text ORDER BY relname) FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r', 'p') AND relrowsecurity AND relforcerowsecurity"));
        Assert.Equal(["schema_migrations"], await ReadAsync<string[]>(AsOwner, null,
            "SELECT array_agg(relname::text) FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r', 'p', 'v', 'm') AND NOT (relrowsecurity AND relforcerowsecurity)"));
        Assert.Equal(["kerass_owner"], await ReadAsync<string[]>(AsOwner, null,
            "SELECT array_agg(DISTINCT tableowner::text) FROM pg_tables WHERE schemaname = 'public'"));
        Assert.Equal(3L, await ReadAsync<long>(AsOwner, null,
            "SELECT count(*) FROM pg_roles WHERE rolname LIKE 'kerass%' AND NOT (rolsuper OR rolbypassrls OR rolcreaterole OR rolcreatedb OR rolreplication)"));
        Assert.Equal(0L, await ReadAsync<long>(AsOwner, null,
            "SELECT count(*) FROM pg_auth_members WHERE member IN (SELECT oid FROM pg_roles WHERE rolname LIKE 'kerass%')"));
    }

    private static async Task<DeviceIdentity> DeviceWithReportAsync(Guid? organization = null)
    {
        var agent = await NewAgentAsync(organization);
        await SaveAsync(AsApi, agent);
        return agent.Device;
    }

    private static async Task SaveAsync(NpgsqlDataSource account, Agent agent)
    {
        var json = agent.Report();
        Assert.Equal(SaveResult.Saved, await new ReportStore(account).SaveAsync(agent.Credential.Hash(), json, new ReportValidator().Validate(json), Stop));
    }
}
