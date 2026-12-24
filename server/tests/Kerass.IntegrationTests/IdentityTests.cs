using System.Security.Cryptography;
using Kerass.Core;
using Kerass.Storage;
using Npgsql;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;

namespace Kerass.IntegrationTests;

// Alta, autenticación y auditoría en la base de datos (D-44). Las órdenes administrativas van aquí en SQL: su programa llegará después.
public sealed class IdentityTests
{
    private const string Denied = PostgresErrorCodes.InsufficientPrivilege;
    private const string Duplicate = PostgresErrorCodes.UniqueViolation;
    private const string CheckFailed = PostgresErrorCodes.CheckViolation;
    private const string Enroll = "SELECT count(*) FROM enroll_device($1, $2, $3)";
    private const string AddCode = "INSERT INTO enrollment_codes (organization_id, device_id, code_hash) VALUES ($1, $2, $3)";
    private const string LockDevice = "SELECT 1 FROM devices WHERE id = $1 FOR UPDATE";
    private const string OpenCodes = "SELECT count(*) FROM enrollment_codes WHERE used_at IS NULL AND cancelled_at IS NULL";
    private const string ActiveCredentials = "SELECT count(*) FROM agent_credentials WHERE revoked_at IS NULL";

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    // --- Alta y autenticación ---

    [Fact]
    public async Task El_alta_da_acceso_solo_a_ese_equipo_y_queda_en_la_auditoria()
    {
        var device = await NewDeviceAsync();
        await NewDeviceAsync(device.OrganizationId);
        var (installation, secret) = (Guid.NewGuid(), NewHash());

        Assert.Equal(device, await EnrollAsync(await IssueAsync(device), installation, secret));

        Assert.Equal(device, await AuthenticateAsync(secret));
        Assert.Equal(installation, await InstallationAsync(device));
        Assert.Equal(0L, await ReadAsync<long>(AsAdmin, device, OpenCodes));
        Assert.Equal($"kerass_api|device.enrolled|{device.DeviceId}", await ReadAsync<string>(AsAdmin, device,
            "SELECT string_agg(concat_ws('|', actor, action, device_id), ';') FROM audit_log"));
        Assert.True(await ReadAsync<bool>(AsAdmin, device, "SELECT bool_and(occurred_at BETWEEN now() - interval '1 minute' AND now()) FROM audit_log"));
    }

    [Fact]
    public async Task El_codigo_dura_quince_minutos() =>
        Assert.True(await ReadAsync<bool>(AsAdmin, await DeviceWithCodeAsync(),
            "SELECT bool_and(expires_at - created_at = interval '15 minutes') FROM enrollment_codes"));

    [Fact]
    public async Task Una_nueva_alta_sustituye_la_credencial_y_conserva_la_ficha_y_los_informes()
    {
        var (device, _, first) = await EnrolledAsync();
        var json = Samples.Bytes("examples", "report-ok");
        await new ReportStore(AsApi).SaveAsync(device, json, new ReportValidator().Validate(json), Stop);
        var (reinstalled, second) = (Guid.NewGuid(), NewHash());

        var code = await IssueAsync(device);
        // Emitir el código todavía no quita el acceso.
        Assert.Equal(device, await AuthenticateAsync(first));
        Assert.Equal(device, await EnrollAsync(code, reinstalled, second));

        Assert.Null(await AuthenticateAsync(first));
        Assert.Equal(device, await AuthenticateAsync(second));
        Assert.Equal(reinstalled, await InstallationAsync(device));
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, device, "SELECT count(*) FROM devices"));
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, device, "SELECT count(*) FROM reports"));
    }

    [Theory]
    [InlineData("desconocido")]
    [InlineData("usado")]
    [InlineData("cancelado")]
    [InlineData("caducado")]
    [InlineData("vacío")]
    public async Task Un_codigo_que_no_sirve_no_cambia_nada(string state)
    {
        var (device, installation, secret) = await EnrolledAsync();
        var code = await IssueAsync(device);
        switch (state)
        {
            case "desconocido": code = NewHash(); break;
            case "usado":
                secret = NewHash();
                Assert.NotNull(await EnrollAsync(code, installation, secret));
                break;
            case "cancelado": Assert.Equal(1, await RunAsync(AsAdmin, device, "UPDATE enrollment_codes SET cancelled_at = now()")); break;
            case "caducado": await ExpireAsync(code); break;
            case "vacío": code = []; break;
        }
        var before = await StateAsync(device);

        Assert.Null(await EnrollAsync(code, Guid.NewGuid(), NewHash()));

        Assert.Equal(before, await StateAsync(device));
        Assert.Equal(device, await AuthenticateAsync(secret));
    }

    [Fact]
    public async Task Un_dato_nulo_no_da_de_alta_ni_autentica()
    {
        var device = await NewDeviceAsync();
        var code = await IssueAsync(device);

        Assert.Equal(0L, await ReadAsync<long>(AsApi, null, "SELECT count(*) FROM enroll_device($1, NULL, $2)", code, NewHash()));
        Assert.Equal(0L, await ReadAsync<long>(AsApi, null, "SELECT count(*) FROM enroll_device($1, $2, NULL)", code, Guid.NewGuid()));
        Assert.Equal(0L, await ReadAsync<long>(AsApi, null, "SELECT count(*) FROM authenticate_agent(NULL)"));
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, device, OpenCodes));
    }

    [Fact]
    public async Task Una_credencial_desconocida_no_autentica_y_un_codigo_no_sirve_como_credencial()
    {
        var code = await IssueAsync(await NewDeviceAsync());

        Assert.Null(await AuthenticateAsync(NewHash()));
        Assert.Null(await AuthenticateAsync(code));
    }

    // --- Atomicidad ---

    // Una restricción temporal hace fallar justo ese paso, y solo para este equipo.
    [Theory]
    [InlineData("agent_credentials")]
    [InlineData("audit_log")]
    public async Task Si_falla_un_paso_no_se_gasta_el_codigo_ni_cambia_la_credencial(string table)
    {
        var (device, _, secret) = await EnrolledAsync();
        var (code, next) = (await IssueAsync(device), NewHash());
        var before = await StateAsync(device);

        await RunAsync(AsOwner, null, $"ALTER TABLE {table} ADD CONSTRAINT fallo_de_prueba CHECK (device_id IS DISTINCT FROM '{device.DeviceId}') NOT VALID");
        try { Assert.Equal(CheckFailed, await ErrorOfAsync(AsApi, null, Enroll, code, Guid.NewGuid(), next)); }
        finally { await RunAsync(AsOwner, null, $"ALTER TABLE {table} DROP CONSTRAINT fallo_de_prueba"); }

        Assert.Equal(before, await StateAsync(device));
        Assert.Equal(device, await AuthenticateAsync(secret));
        Assert.Null(await AuthenticateAsync(next));
        // El mismo código sigue sirviendo.
        Assert.Equal(device, await EnrollAsync(code, Guid.NewGuid(), next));
    }

    [Fact]
    public async Task Una_instalacion_de_otra_ficha_se_rechaza_sin_gastar_el_codigo()
    {
        var (other, installation, _) = await EnrolledAsync();
        var device = await NewDeviceAsync(other.OrganizationId);
        var code = await IssueAsync(device);
        var before = await StateAsync(device);

        Assert.Equal(Duplicate, await ErrorOfAsync(AsApi, null, Enroll, code, installation, NewHash()));

        Assert.Equal(before, await StateAsync(device));
        Assert.Equal(device, await EnrollAsync(code, Guid.NewGuid(), NewHash()));
    }

    [Fact]
    public async Task Un_alta_sin_confirmar_no_deja_nada()
    {
        var device = await NewDeviceAsync();
        var code = await IssueAsync(device);
        var before = await StateAsync(device);

        await using (var session = await Session.OpenAsync(AsApi, null))
        {
            Assert.Equal(1L, await session.ReadAsync<long>(Enroll, code, Guid.NewGuid(), NewHash()));
        }

        Assert.Equal(before, await StateAsync(device));
    }

    [Fact]
    public async Task Una_operacion_administrativa_se_deshace_si_falla_su_auditoria()
    {
        var device = await NewDeviceAsync();

        await using (var session = await Session.OpenAsync(AsAdmin, device))
        {
            await session.RunAsync(AddCode, device.OrganizationId, device.DeviceId, NewHash());
            var error = await Assert.ThrowsAsync<PostgresException>(() =>
                session.RunAsync("INSERT INTO audit_log (organization_id, device_id, action) VALUES ($1, $2, 'inventada')", device.OrganizationId, device.DeviceId));
            Assert.Equal(CheckFailed, error.SqlState);
        }

        Assert.Equal(0L, await ReadAsync<long>(AsAdmin, device, "SELECT count(*) FROM enrollment_codes"));
    }

    // --- Concurrencia ---

    [Fact]
    public async Task Veinte_altas_simultaneas_con_un_codigo_dejan_una_credencial()
    {
        await using var pool = NpgsqlDataSource.Create(Connect("kerass_api", "prueba-api", pool: 10));
        var device = await NewDeviceAsync();
        var code = await IssueAsync(device);
        var secrets = Enumerable.Range(0, 20).Select(_ => NewHash()).ToArray();

        var results = await Task.WhenAll(secrets.Select(secret => EnrollAsync(code, Guid.NewGuid(), secret, pool)));

        Assert.Single(results, result => result == device);
        Assert.Equal(19, results.Count(result => result is null));
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, device, "SELECT count(*) FROM agent_credentials"));
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, device, "SELECT count(*) FROM audit_log"));
        Assert.Equal(device, await AuthenticateAsync(secrets[Array.IndexOf(results, device)]));
    }

    [Fact]
    public async Task Dos_codigos_abiertos_a_la_vez_para_un_equipo_son_imposibles()
    {
        var device = await NewDeviceAsync();

        var errors = await Task.WhenAll(Enumerable.Range(0, 4).Select(_ =>
            ErrorOfAsync(AsAdmin, device, AddCode, device.OrganizationId, device.DeviceId, NewHash())));

        Assert.Single(errors, error => error is null);
        Assert.Equal(3, errors.Count(error => error == Duplicate));
    }

    [Fact]
    public async Task Si_la_revocacion_llega_antes_el_alta_falla()
    {
        var (device, _, secret) = await EnrolledAsync();
        var (code, next) = (await IssueAsync(device), NewHash());

        // El alta llega cuando la revocación solo tiene la ficha. Si no la esperase, tomaría el código y se bloquearían mutuamente.
        await using var revoke = await Session.OpenAsync(AsAdmin, device);
        await revoke.RunAsync(LockDevice, device.DeviceId);
        await using var enroll = await Session.OpenAsync(AsApi, null);
        var pending = enroll.ReadAsync<long>(Enroll, code, Guid.NewGuid(), next);
        await WaitUntilBlockedAsync(enroll);
        await RevokeAsync(revoke, device);
        await revoke.CommitAsync();

        Assert.Equal(0L, await pending);
        await enroll.CommitAsync();
        Assert.Null(await AuthenticateAsync(secret));
        Assert.Null(await AuthenticateAsync(next));
    }

    [Fact]
    public async Task Si_el_alta_llega_antes_la_revocacion_anula_la_credencial_nueva()
    {
        var (device, _, secret) = await EnrolledAsync();
        var (code, next) = (await IssueAsync(device), NewHash());

        await using var enroll = await Session.OpenAsync(AsApi, null);
        Assert.Equal(1L, await enroll.ReadAsync<long>(Enroll, code, Guid.NewGuid(), next));
        await using var revoke = await Session.OpenAsync(AsAdmin, device);
        var pending = RevokeAsync(revoke, device);
        await WaitUntilBlockedAsync(revoke);
        await enroll.CommitAsync();
        await pending;
        await revoke.CommitAsync();

        Assert.Null(await AuthenticateAsync(secret));
        Assert.Null(await AuthenticateAsync(next));
        Assert.Equal(0L, await ReadAsync<long>(AsAdmin, device, ActiveCredentials));
        Assert.Equal(0L, await ReadAsync<long>(AsAdmin, device, OpenCodes));
    }

    // --- Permisos y aislamiento ---

    [Fact]
    public async Task Revocar_y_cancelar_no_tienen_marcha_atras()
    {
        var (device, _, secret) = await EnrolledAsync();
        var code = await IssueAsync(device);
        // Una fila abierta solo admite cerrarse.
        Assert.Equal(Denied, await ErrorOfAsync(AsAdmin, device, "UPDATE agent_credentials SET revoked_at = NULL"));

        Assert.Equal(1, await RunAsync(AsAdmin, device, "UPDATE agent_credentials SET revoked_at = now()"));
        Assert.Null(await AuthenticateAsync(secret));
        Assert.Equal(1, await RunAsync(AsAdmin, device, "UPDATE enrollment_codes SET cancelled_at = now()"));

        Assert.Equal(0, await RunAsync(AsAdmin, device, "UPDATE agent_credentials SET revoked_at = NULL"));
        Assert.Equal(0, await RunAsync(AsAdmin, device, "UPDATE enrollment_codes SET cancelled_at = NULL"));
        Assert.Null(await AuthenticateAsync(secret));
        Assert.Null(await EnrollAsync(code, Guid.NewGuid(), NewHash()));
    }

    [Theory]
    [InlineData("SELECT code_hash FROM enrollment_codes")]
    [InlineData("SELECT * FROM enrollment_codes")]
    [InlineData("SELECT count(*) FROM enrollment_codes WHERE code_hash = sha256('x')")]
    [InlineData("SELECT secret_hash FROM agent_credentials")]
    [InlineData("UPDATE enrollment_codes SET expires_at = now() + interval '1 year'")]
    [InlineData("UPDATE enrollment_codes SET used_at = NULL")]
    [InlineData("INSERT INTO enrollment_codes (expires_at) VALUES (now() + interval '1 year')")]
    [InlineData("DELETE FROM enrollment_codes")]
    [InlineData("INSERT INTO agent_credentials (secret_hash) VALUES (sha256('x'))")]
    [InlineData("UPDATE agent_credentials SET secret_hash = sha256('x')")]
    [InlineData("DELETE FROM agent_credentials")]
    [InlineData("UPDATE devices SET installation_id = gen_random_uuid()")]
    [InlineData("INSERT INTO devices (installation_id) VALUES (gen_random_uuid())")]
    [InlineData("UPDATE audit_log SET actor = 'x'")]
    [InlineData("DELETE FROM audit_log")]
    [InlineData("TRUNCATE audit_log")]
    [InlineData("INSERT INTO audit_log (actor) VALUES ('kerass_api')")]
    [InlineData("INSERT INTO audit_log (occurred_at) VALUES ('2020-01-01')")]
    [InlineData("INSERT INTO audit_log (organization_id, device_id, action) SELECT organization_id, id, 'device.enrolled' FROM devices")]
    [InlineData("SELECT * FROM enroll_device(sha256('x'), gen_random_uuid(), sha256('y'))")]
    [InlineData("SELECT * FROM authenticate_agent(sha256('x'))")]
    [InlineData("ALTER TABLE audit_log DISABLE ROW LEVEL SECURITY")]
    [InlineData("SET ROLE kerass_owner")]
    public async Task La_administracion_no_puede(string sql) =>
        Assert.Equal(Denied, await ErrorOfAsync(AsAdmin, (await EnrolledAsync()).Device, sql));

    [Fact]
    public async Task Ni_la_propietaria_cambia_la_auditoria()
    {
        var (device, _, _) = await EnrolledAsync();

        foreach (var sql in new[] { "UPDATE audit_log SET actor = 'x'", "DELETE FROM audit_log", "TRUNCATE audit_log" })
        {
            Assert.Equal(Denied, await ErrorOfAsync(AsOwner, device, sql));
        }
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, device, "SELECT count(*) FROM audit_log"));
    }

    [Fact]
    public async Task La_administracion_no_alcanza_la_identidad_de_otra_organizacion()
    {
        var (mine, _, _) = await EnrolledAsync();
        var (stranger, _, secret) = await EnrolledAsync();
        await IssueAsync(mine);
        await IssueAsync(stranger);

        foreach (var table in new[] { "enrollment_codes", "agent_credentials", "audit_log" })
        {
            Assert.Equal([mine.OrganizationId], await ReadAsync<Guid[]>(AsAdmin, mine, $"SELECT array_agg(DISTINCT organization_id) FROM {table}"));
        }
        await RunAsync(AsAdmin, mine, "UPDATE agent_credentials SET revoked_at = now()");
        await RunAsync(AsAdmin, mine, "UPDATE enrollment_codes SET cancelled_at = now()");
        Assert.Equal(stranger, await AuthenticateAsync(secret));
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, stranger, OpenCodes));

        Assert.Equal(Denied, await ErrorOfAsync(AsAdmin, mine, AddCode, stranger.OrganizationId, stranger.DeviceId, NewHash()));
        Assert.Equal(Denied, await ErrorOfAsync(AsAdmin, mine, "INSERT INTO audit_log (organization_id, device_id, action) VALUES ($1, $2, 'device.revoked')", stranger.OrganizationId, stranger.DeviceId));
        // Organización propia con un equipo ajeno: lo impide la clave foránea.
        Assert.Equal(PostgresErrorCodes.ForeignKeyViolation, await ErrorOfAsync(AsAdmin, mine, AddCode, mine.OrganizationId, stranger.DeviceId, NewHash()));
    }

    // Quien llama no hereda el equipo ni el secreto con los que ha trabajado la función.
    [Fact]
    public async Task Las_funciones_no_dejan_contexto()
    {
        const string Context = "SELECT concat(current_setting('kerass.organization_id', true), current_setting('kerass.device_id', true), current_setting('kerass.presented_hash', true))";
        var device = await NewDeviceAsync();
        var (code, secret) = (await IssueAsync(device), NewHash());

        await using var session = await Session.OpenAsync(AsApi, null);
        Assert.Equal(1L, await session.ReadAsync<long>(Enroll, code, Guid.NewGuid(), secret));
        Assert.Equal("", await session.ReadAsync<string>(Context));
        Assert.Equal(1L, await session.ReadAsync<long>("SELECT count(*) FROM authenticate_agent($1)", secret));
        Assert.Equal("", await session.ReadAsync<string>(Context));
        Assert.Equal(0L, await session.ReadAsync<long>("SELECT count(*) FROM devices"));
    }

    // Conocer un identificador no da acceso, aunque la API lo indique como contexto.
    [Fact]
    public async Task Indicar_un_equipo_no_ayuda_a_autenticar()
    {
        var (device, _, _) = await EnrolledAsync();

        Assert.Equal(0L, await ReadAsync<long>(AsApi, device, "SELECT count(*) FROM authenticate_agent($1)", NewHash()));
        Assert.Equal(0L, await ReadAsync<long>(AsApi, device, Enroll, NewHash(), Guid.NewGuid(), NewHash()));
    }

    [Fact]
    public async Task Solo_la_API_ejecuta_las_dos_funciones_y_son_las_unicas_con_permisos_ajenos()
    {
        Assert.Equal("authenticate_agent|t|f|f;enroll_device|t|f|f", await ReadAsync<string>(AsOwner, null,
            """
            SELECT string_agg(concat_ws('|', proname, has_function_privilege('kerass_api', oid, 'EXECUTE'), has_function_privilege('kerass_admin', oid, 'EXECUTE'),
                EXISTS (SELECT 1 FROM aclexplode(proacl) WHERE grantee = 0)), ';' ORDER BY proname)
            FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND prosecdef
                AND proowner = 'kerass_owner'::regrole AND proconfig = ARRAY['search_path=pg_catalog, public, pg_temp']
            """));
        Assert.Equal(2L, await ReadAsync<long>(AsOwner, null, "SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND prosecdef"));
    }

    [Fact]
    public async Task La_base_rechaza_hashes_de_otro_tamano_y_codigos_en_dos_estados()
    {
        var device = await NewDeviceAsync();
        Assert.Equal(CheckFailed, await ErrorOfAsync(AsAdmin, device, AddCode, device.OrganizationId, device.DeviceId, new byte[31]));

        var code = await IssueAsync(device);
        Assert.Equal(CheckFailed, await ErrorOfAsync(AsApi, null, Enroll, code, Guid.NewGuid(), new byte[31]));
        await using var owner = await Session.OpenAsync(AsOwner, null);
        await owner.RunAsync("SELECT set_config('kerass.presented_hash', $1, true)", Convert.ToHexString(code));
        var error = await Assert.ThrowsAsync<PostgresException>(() => owner.RunAsync("UPDATE enrollment_codes SET used_at = now(), cancelled_at = now()"));
        Assert.Equal(CheckFailed, error.SqlState);
    }

    // --- Ayudas ---

    private static byte[] NewHash() => RandomNumberGenerator.GetBytes(32);

    private static async Task<byte[]> IssueAsync(DeviceIdentity device)
    {
        var code = NewHash();
        await RunAsync(AsAdmin, device, AddCode, device.OrganizationId, device.DeviceId, code);
        return code;
    }

    private static async Task<DeviceIdentity> DeviceWithCodeAsync()
    {
        var device = await NewDeviceAsync();
        await IssueAsync(device);
        return device;
    }

    private static async Task<(DeviceIdentity Device, Guid Installation, byte[] Secret)> EnrolledAsync()
    {
        var device = await NewDeviceAsync();
        var (installation, secret) = (Guid.NewGuid(), NewHash());
        Assert.Equal(device, await EnrollAsync(await IssueAsync(device), installation, secret));
        return (device, installation, secret);
    }

    private static Task<DeviceIdentity?> EnrollAsync(byte[] code, Guid installation, byte[] secret, NpgsqlDataSource? account = null) =>
        IdentityAsync(account ?? AsApi, "SELECT organization, device FROM enroll_device($1, $2, $3)", code, installation, secret);

    private static Task<DeviceIdentity?> AuthenticateAsync(byte[] secret) =>
        IdentityAsync(AsApi, "SELECT organization, device FROM authenticate_agent($1)", secret);

    private static async Task<DeviceIdentity?> IdentityAsync(NpgsqlDataSource account, string sql, params object[] values)
    {
        await using var command = account.CreateCommand(sql);
        foreach (var value in values) { command.Parameters.Add(new() { Value = value }); }
        await using var reader = await command.ExecuteReaderAsync(Stop);
        return await reader.ReadAsync(Stop) ? new(reader.GetGuid(0), reader.GetGuid(1)) : null;
    }

    private static Task<Guid> InstallationAsync(DeviceIdentity device) =>
        ReadAsync<Guid>(AsAdmin, device, "SELECT installation_id FROM devices WHERE id = $1", device.DeviceId);

    // Todo lo que un alta puede cambiar, para comparar antes y después.
    private static Task<string> StateAsync(DeviceIdentity device) => ReadAsync<string>(AsAdmin, device,
        """
        SELECT concat_ws('#',
            (SELECT string_agg(concat_ws('|', id, installation_id), ';' ORDER BY id) FROM devices),
            (SELECT string_agg(concat_ws('|', id, expires_at, used_at, cancelled_at), ';' ORDER BY id) FROM enrollment_codes),
            (SELECT string_agg(concat_ws('|', id, coalesce(revoked_at::text, 'activa')), ';' ORDER BY id) FROM agent_credentials),
            (SELECT count(*) FROM audit_log))
        """);

    private static async Task ExpireAsync(byte[] code)
    {
        await using var session = await Session.OpenAsync(AsOwner, null);
        await session.RunAsync("SELECT set_config('kerass.presented_hash', $1, true)", Convert.ToHexString(code));
        await session.RunAsync("UPDATE enrollment_codes SET expires_at = now()");
        await session.CommitAsync();
    }

    private static async Task RevokeAsync(Session session, DeviceIdentity device)
    {
        await session.RunAsync(LockDevice, device.DeviceId);
        await session.RunAsync("UPDATE enrollment_codes SET cancelled_at = now() WHERE used_at IS NULL AND cancelled_at IS NULL");
        await session.RunAsync("UPDATE agent_credentials SET revoked_at = now() WHERE revoked_at IS NULL");
        await session.RunAsync("INSERT INTO audit_log (organization_id, device_id, action) VALUES ($1, $2, 'device.revoked')", device.OrganizationId, device.DeviceId);
    }

    private static async Task WaitUntilBlockedAsync(Session session)
    {
        for (var attempt = 0; attempt < 100; attempt++)
        {
            if (await ReadAsync<bool>(AsOwner, null, "SELECT cardinality(pg_blocking_pids($1)) > 0", session.ProcessId)) { return; }
            await Task.Delay(50, Stop);
        }
        Assert.Fail("La segunda operación no ha esperado a la primera.");
    }

    // Una transacción que la prueba mantiene abierta. Sin CommitAsync, se deshace al cerrarla.
    private sealed class Session(NpgsqlConnection connection, NpgsqlTransaction transaction) : IAsyncDisposable
    {
        public int ProcessId => connection.ProcessID;

        public static async Task<Session> OpenAsync(NpgsqlDataSource account, DeviceIdentity? device)
        {
            var connection = await account.OpenConnectionAsync(Stop);
            var session = new Session(connection, await connection.BeginTransactionAsync(Stop));
            if (device is not null) { await session.RunAsync("SELECT set_config('kerass.organization_id', $1, true)", device.OrganizationId.ToString()); }
            return session;
        }

        public async Task RunAsync(string sql, params object[] values)
        {
            await using var command = Command(sql, values);
            await command.ExecuteNonQueryAsync(Stop);
        }

        public async Task<T> ReadAsync<T>(string sql, params object[] values)
        {
            await using var command = Command(sql, values);
            return (T)(await command.ExecuteScalarAsync(Stop))!;
        }

        public Task CommitAsync() => transaction.CommitAsync(Stop);

        public async ValueTask DisposeAsync()
        {
            await transaction.DisposeAsync();
            await connection.DisposeAsync();
        }

        private NpgsqlCommand Command(string sql, object[] values)
        {
            var command = new NpgsqlCommand(sql, connection);
            foreach (var value in values) { command.Parameters.Add(new() { Value = value }); }
            return command;
        }
    }
}
