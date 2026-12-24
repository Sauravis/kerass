using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;
using Kerass.Admin;
using Kerass.Storage;
using Npgsql;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;

namespace Kerass.IntegrationTests;

// Operaciones administrativas y herramienta de consola (D-44), contra PostgreSQL real.
public sealed partial class AdministrationTests
{
    private const string OpenCodes = "SELECT count(*) FROM enrollment_codes WHERE used_at IS NULL AND cancelled_at IS NULL";
    private const string ActiveCredentials = "SELECT count(*) FROM agent_credentials WHERE revoked_at IS NULL";
    private const string Actions = "SELECT coalesce(string_agg(action, ',' ORDER BY id), '') FROM audit_log";

    private static readonly DeviceAdministration Administration = new(AsAdmin);

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    [GeneratedRegex("kerass_enroll_[A-Za-z0-9_-]{43}")]
    private static partial Regex CodePattern { get; }

    [GeneratedRegex("[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}")]
    private static partial Regex IdPattern { get; }

    // --- Secretos ---

    [Fact]
    public void Cada_codigo_es_distinto_y_solo_se_ve_al_pedirlo()
    {
        var codes = Enumerable.Range(0, 1000).Select(_ => Secret.NewEnrollmentCode()).ToArray();

        Assert.Equal(1000, codes.Select(code => code.Reveal()).Distinct().Count());
        Assert.All(codes, code => Assert.Matches($"^{CodePattern}$", code.Reveal()));
        Assert.Equal(SHA256.HashData(System.Text.Encoding.ASCII.GetBytes(codes[0].Reveal())), codes[0].Hash());

        var issued = new IssuedCode(codes[0], "Puesto", DateTime.UtcNow, false);
        foreach (var text in new[] { $"{codes[0]}", $"{issued}", JsonSerializer.Serialize(issued) }) { Assert.DoesNotContain(codes[0].Reveal()[14..], text); }
    }

    // --- Recorrido completo, con la herramienta ---

    [Fact]
    public async Task La_herramienta_cubre_el_recorrido_completo()
    {
        var organization = IdIn(await OkAsync("organization", "create", "--name", "Ficticia Ñandú"));
        Assert.Contains("Ficticia Ñandú", LineWith(organization, await OkAsync("organization", "list")));
        Assert.Contains("No hay equipos", await OkAsync("device", "list", "--organization", organization));

        var device = IdIn(await OkAsync("device", "create", "--organization", organization, "--alias", "Recepción 2"));
        var identity = new DeviceIdentity(new(organization), new(device));
        await AssertStateAsync("sin alta");

        var first = CodeIn(await OkAsync("device", "enroll", "--organization", organization, "--device", device));
        await AssertStateAsync("código pendiente");
        var second = await OkAsync("device", "enroll", "--organization", organization, "--device", device);
        Assert.DoesNotContain("ya tiene acceso", second);

        var secret = NewHash();
        Assert.Null(await EnrollAsync(Secret.HashOf(first), Guid.NewGuid(), NewHash()));
        Assert.Equal(identity, await EnrollAsync(Secret.HashOf(CodeIn(second)), Guid.NewGuid(), secret));
        await AssertStateAsync("activo");

        // Preparar la renovación no quita el acceso; revocar quita el acceso y también el código.
        var renewal = await OkAsync("device", "enroll", "--organization", organization, "--device", device);
        Assert.Contains("ya tiene acceso", renewal);
        await AssertStateAsync("activo");
        Assert.Equal(identity, await AuthenticateAsync(secret));
        Assert.Contains("Acceso retirado", await OkAsync("device", "revoke", "--organization", organization, "--device", device));
        await AssertStateAsync("revocado");
        Assert.Null(await AuthenticateAsync(secret));
        Assert.Null(await EnrollAsync(Secret.HashOf(CodeIn(renewal)), Guid.NewGuid(), NewHash()));

        // Repetirlo no falla ni añade otra entrada.
        Assert.Contains("No se ha cambiado nada", await OkAsync("device", "revoke", "--organization", organization, "--device", device));

        var audit = await OkAsync("audit", "list", "--organization", organization);
        Assert.Equal(
            ["kerass_admin device.revoked", "kerass_admin code.issued", "kerass_api device.enrolled", "kerass_admin code.issued", "kerass_admin code.issued", "kerass_admin device.created", "kerass_admin organization.created"],
            audit.Split('\n', StringSplitOptions.RemoveEmptyEntries).Skip(1).Select(line => string.Join(' ', line.Split("  ", StringSplitOptions.RemoveEmptyEntries).Skip(1).Take(2).Select(cell => cell.Trim()))));
        Assert.Equal(3, (await OkAsync("audit", "list", "--organization", organization, "--limit", "2")).Split('\n', StringSplitOptions.RemoveEmptyEntries).Length);

        async Task AssertStateAsync(string state)
        {
            var line = LineWith(device, await OkAsync("device", "list", "--organization", organization));
            Assert.Contains($"  {state} ", line);
            Assert.EndsWith("Recepción 2", line);
        }
    }

    [Fact]
    public async Task Un_codigo_caducado_no_cuenta_como_pendiente_y_se_puede_emitir_otro()
    {
        var device = await NewDeviceAsync();
        var old = (await IssueAsync(device)).Code;
        await ExpireAsync(old);

        Assert.Equal(DeviceState.NotEnrolled, (await ListAsync(device)).State);
        Assert.Equal(device, await EnrollAsync((await IssueAsync(device)).Code.Hash(), Guid.NewGuid(), NewHash()));
    }

    // --- Filtraciones ---

    [Fact]
    public async Task Con_la_salida_redirigida_no_se_crea_ningun_codigo()
    {
        var device = await NewDeviceAsync();
        await IssueAsync(device);
        var before = await ReadAsync<string>(AsAdmin, device, "SELECT string_agg(concat_ws('|', id, cancelled_at), ';') FROM enrollment_codes");

        var (code, output, error) = await RunCliAsync(AsAdmin, redirected: true, "device", "enroll", "--organization", $"{device.OrganizationId}", "--device", $"{device.DeviceId}");

        Assert.Equal((AdminCli.Rejected, ""), (code, output));
        Assert.Contains("No se ha creado ninguno", error);
        Assert.Equal(before, await ReadAsync<string>(AsAdmin, device, "SELECT string_agg(concat_ws('|', id, cancelled_at), ';') FROM enrollment_codes"));
        // Lo demás sí se puede guardar en un archivo.
        Assert.Equal(AdminCli.Done, (await RunCliAsync(AsAdmin, redirected: true, "device", "list", "--organization", $"{device.OrganizationId}")).Code);
    }

    [Fact]
    public async Task El_codigo_solo_aparece_al_emitirlo()
    {
        var device = await NewDeviceAsync();
        string[] target = ["--organization", $"{device.OrganizationId}", "--device", $"{device.DeviceId}"];
        var issued = await OkAsync(["device", "enroll", .. target]);
        var secret = CodeIn(issued)["kerass_enroll_".Length..];
        Assert.Single(CodePattern.Matches(issued));

        foreach (var text in new[]
        {
            await OkAsync("device", "list", "--organization", $"{device.OrganizationId}"),
            await OkAsync("audit", "list", "--organization", $"{device.OrganizationId}"),
            await OkAsync(["device", "revoke", .. target]),
            await ReadAsync<string>(AsAdmin, device, "SELECT string_agg(concat_ws('|', id, organization_id, device_id, created_at, expires_at, used_at, cancelled_at), ';') FROM enrollment_codes"),
            await ReadAsync<string>(AsAdmin, device, "SELECT string_agg(a::text, ';') FROM audit_log a"),
        }) { Assert.DoesNotContain(secret, text); }
    }

    // Lo escrito puede ser un secreto pegado por error: ningún mensaje lo repite.
    [Theory]
    [InlineData]
    [InlineData("inventada")]
    [InlineData("device", "marca-ficticia")]
    [InlineData("device", "list")]
    [InlineData("device", "list", "--organization")]
    [InlineData("device", "list", "--organization", "marca-ficticia")]
    [InlineData("device", "list", "marca-ficticia", "x")]
    [InlineData("device", "list", "--organization", "00000000-0000-4000-8000-000000000000", "--organization", "00000000-0000-4000-8000-000000000000")]
    [InlineData("device", "list", "--organization", "00000000-0000-4000-8000-000000000000", "--marca-ficticia", "x")]
    [InlineData("organization", "create", "--name", "")]
    [InlineData("organization", "create", "--name", " marca-ficticia")]
    [InlineData("organization", "create", "--name", "marca-ficticia\u001b[31m")]
    [InlineData("organization", "create", "--name", "marca-ficticia\u202e")]
    [InlineData("organization", "create", "--name", "marca-ficticia\ud800")]
    [InlineData("audit", "list", "--organization", "00000000-0000-4000-8000-000000000000", "--limit", "0")]
    [InlineData("audit", "list", "--organization", "00000000-0000-4000-8000-000000000000", "--limit", "501")]
    [InlineData("audit", "list", "--organization", "00000000-0000-4000-8000-000000000000", "--limit", "marca-ficticia")]
    public async Task Una_orden_mal_escrita_se_rechaza_sin_repetir_lo_escrito(params string[] args)
    {
        var (code, output, error) = await RunCliAsync(AsAdmin, redirected: false, args);

        Assert.Equal(AdminCli.BadUsage, code);
        Assert.DoesNotContain("marca-ficticia", output + error);
    }

    [Fact]
    public void Un_nombre_admite_cien_caracteres_y_no_mas()
    {
        Assert.True(DeviceAdministration.IsValidName(new string('ñ', 100)));
        Assert.False(DeviceAdministration.IsValidName(new string('ñ', 101)));
    }

    // --- Aislamiento y permisos ---

    [Fact]
    public async Task Un_equipo_de_otra_organizacion_no_existe_para_nadie_mas()
    {
        var mine = await NewDeviceAsync();
        var stranger = await NewDeviceAsync();
        var secret = NewHash();
        await EnrollAsync((await IssueAsync(stranger)).Code.Hash(), Guid.NewGuid(), secret);
        await IssueAsync(stranger);
        var before = await ReadAsync<string>(AsAdmin, stranger, Actions);

        foreach (var action in new[] { "enroll", "revoke" })
        {
            foreach (var device in new[] { stranger.DeviceId, Guid.NewGuid() })
            {
                var (code, output, error) = await RunCliAsync(AsAdmin, redirected: false, "device", action, "--organization", $"{mine.OrganizationId}", "--device", $"{device}");
                Assert.Equal((AdminCli.Rejected, "", "No existe ese equipo en esa organización."), (code, output, error.Trim()));
            }
        }

        Assert.Equal(before, await ReadAsync<string>(AsAdmin, stranger, Actions));
        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, stranger, OpenCodes));
        Assert.Equal(stranger, await AuthenticateAsync(secret));
        Assert.Equal(mine.DeviceId, Assert.Single(await Administration.ListDevicesAsync(mine.OrganizationId, Stop)).Id);
        Assert.Empty(await Administration.ListAuditAsync(mine.OrganizationId, 50, Stop));
    }

    [Theory]
    [InlineData("device", "list")]
    [InlineData("audit", "list")]
    [InlineData("device", "create", "--alias", "Puesto")]
    public async Task Una_organizacion_inexistente_se_rechaza(params string[] args)
    {
        var (code, _, error) = await RunCliAsync(AsAdmin, redirected: false, [.. args, "--organization", $"{Guid.NewGuid()}"]);

        Assert.Equal((AdminCli.Rejected, "No existe esa organización."), (code, error.Trim()));
    }

    // Una sola conexión, como la herramienta real: cada orden debe ver solo su organización.
    [Fact]
    public async Task Reutilizar_la_conexion_no_arrastra_la_organizacion_anterior()
    {
        await using var single = NpgsqlDataSource.Create(Connect("kerass_admin", "prueba-administracion", pool: 1));
        var administration = new DeviceAdministration(single);
        var (first, second) = (await NewDeviceAsync(), await NewDeviceAsync());

        await administration.IssueCodeAsync(first.OrganizationId, first.DeviceId, Stop);
        await Assert.ThrowsAsync<NotFoundException>(() => administration.RevokeAsync(second.OrganizationId, first.DeviceId, Stop));
        Assert.Equal(second.DeviceId, Assert.Single(await administration.ListDevicesAsync(second.OrganizationId, Stop)).Id);
        Assert.Equal(0L, await ReadAsync<long>(single, null, "SELECT count(*) FROM devices"));
    }

    // Si alguien configurase la herramienta con la cuenta de la API, no podría administrar nada.
    [Fact]
    public async Task Con_la_cuenta_de_la_API_no_funciona()
    {
        var device = await NewDeviceAsync();

        foreach (var args in new string[][] { ["organization", "list"], ["organization", "create", "--name", "Ficticia"], ["device", "revoke", "--organization", $"{device.OrganizationId}", "--device", $"{device.DeviceId}"] })
        {
            Assert.Equal(AdminCli.Unavailable, (await RunCliAsync(AsApi, redirected: false, args)).Code);
        }
    }

    // --- Atomicidad ---

    // Una restricción temporal hace fallar la auditoría, y solo la de esta organización.
    [Fact]
    public async Task Si_falla_la_auditoria_no_se_hace_la_operacion()
    {
        var device = await NewDeviceAsync();
        var secret = NewHash();
        await EnrollAsync((await IssueAsync(device)).Code.Hash(), Guid.NewGuid(), secret);
        var pending = (await IssueAsync(device)).Code;
        var before = await StateAsync();

        await RunAsync(AsOwner, null, $"ALTER TABLE audit_log ADD CONSTRAINT fallo_administrativo CHECK (organization_id <> '{device.OrganizationId}') NOT VALID");
        try
        {
            foreach (var operation in new Func<Task>[]
            {
                () => IssueAsync(device),
                () => Administration.RevokeAsync(device.OrganizationId, device.DeviceId, Stop),
                () => Administration.CreateDeviceAsync(device.OrganizationId, "Otro", Stop),
            }) { Assert.Equal(PostgresErrorCodes.CheckViolation, (await Assert.ThrowsAsync<PostgresException>(operation)).SqlState); }

            var (code, output, error) = await RunCliAsync(AsAdmin, redirected: false, "device", "enroll", "--organization", $"{device.OrganizationId}", "--device", $"{device.DeviceId}");
            Assert.Equal((AdminCli.Unavailable, ""), (code, output));
            Assert.Equal("La base de datos ha rechazado la operación (código 23514).", error.Trim());
        }
        finally { await RunAsync(AsOwner, null, "ALTER TABLE audit_log DROP CONSTRAINT fallo_administrativo"); }

        Assert.Equal(before, await StateAsync());
        Assert.Equal(device, await AuthenticateAsync(secret));
        // El código que ya estaba emitido sigue sirviendo.
        Assert.Equal(device, await EnrollAsync(pending.Hash(), Guid.NewGuid(), NewHash()));

        Task<string> StateAsync() => ReadAsync<string>(AsAdmin, device,
            $"SELECT concat_ws('#', (SELECT count(*) FROM devices), ({OpenCodes}), (SELECT count(*) FROM enrollment_codes), ({ActiveCredentials}), ({Actions}))");
    }

    // --- Concurrencia ---

    [Fact]
    public async Task Veinte_emisiones_simultaneas_dejan_un_solo_codigo_util()
    {
        var device = await NewDeviceAsync();

        var issued = await Task.WhenAll(Enumerable.Range(0, 20).Select(_ => IssueAsync(device)));

        Assert.Equal(1L, await ReadAsync<long>(AsAdmin, device, OpenCodes));
        var results = new List<DeviceIdentity?>();
        foreach (var item in issued) { results.Add(await EnrollAsync(item.Code.Hash(), Guid.NewGuid(), NewHash())); }
        Assert.Single(results, result => result == device);
        Assert.Equal(20, (await Administration.ListAuditAsync(device.OrganizationId, 50, Stop)).Count(entry => entry.Action == "code.issued"));
    }

    // Sea cual sea el orden, después de revocar no queda acceso y nadie se bloquea.
    [Fact]
    public async Task Revocar_durante_un_alta_nunca_deja_acceso()
    {
        for (var round = 0; round < 30; round++)
        {
            var device = await NewDeviceAsync();
            var (first, second) = (NewHash(), NewHash());
            await EnrollAsync((await IssueAsync(device)).Code.Hash(), Guid.NewGuid(), first);
            var code = (await IssueAsync(device)).Code.Hash();

            var enroll = EnrollAsync(code, Guid.NewGuid(), second);
            var revoke = Administration.RevokeAsync(device.OrganizationId, device.DeviceId, Stop);
            await Task.WhenAll(enroll, revoke);

            Assert.True(await revoke);
            Assert.Null(await AuthenticateAsync(first));
            Assert.Null(await AuthenticateAsync(second));
            Assert.Equal(DeviceState.Revoked, (await ListAsync(device)).State);
        }
    }

    // --- Base de datos no disponible ---

    [Fact]
    public async Task Si_no_hay_base_de_datos_lo_dice_sin_detalles()
    {
        await using var stopped = NpgsqlDataSource.Create("Host=127.0.0.1;Port=1;Database=kerass;Username=kerass_admin;Password=marca-ficticia;Timeout=2");
        await using var wrongPassword = NpgsqlDataSource.Create(Connect("kerass_admin", "marca-ficticia"));

        foreach (var account in new[] { stopped, wrongPassword })
        {
            var (code, output, error) = await RunCliAsync(account, redirected: false, "organization", "list");
            Assert.Equal((AdminCli.Unavailable, ""), (code, output));
            Assert.DoesNotContain("marca-ficticia", error);
            Assert.DoesNotContain("kerass_admin", error);
        }
    }

    [Fact]
    public async Task Si_el_equipo_esta_ocupado_no_espera_para_siempre()
    {
        var device = await NewDeviceAsync();
        await using var impatient = NpgsqlDataSource.Create(Connect("kerass_admin", "prueba-administracion") + ";Options=-c lock_timeout=200ms");
        await using var holder = await AsAdmin.OpenConnectionAsync(Stop);
        await using var transaction = await holder.BeginTransactionAsync(Stop);
        await using var hold = new NpgsqlCommand($"SELECT set_config('kerass.organization_id', '{device.OrganizationId}', true); SELECT 1 FROM devices FOR UPDATE", holder);
        await hold.ExecuteNonQueryAsync(Stop);

        var (code, _, error) = await RunCliAsync(impatient, redirected: false, "device", "revoke", "--organization", $"{device.OrganizationId}", "--device", $"{device.DeviceId}");

        Assert.Equal(AdminCli.Unavailable, code);
        Assert.Contains("ocupada", error);
    }

    // --- Ayudas ---

    private static byte[] NewHash() => RandomNumberGenerator.GetBytes(32);

    private static Task<IssuedCode> IssueAsync(DeviceIdentity device) => Administration.IssueCodeAsync(device.OrganizationId, device.DeviceId, Stop);

    private static async Task<DeviceSummary> ListAsync(DeviceIdentity device) =>
        (await Administration.ListDevicesAsync(device.OrganizationId, Stop)).Single(item => item.Id == device.DeviceId);

    private static async Task ExpireAsync(Secret code)
    {
        await using var connection = await AsOwner.OpenConnectionAsync(Stop);
        await using var transaction = await connection.BeginTransactionAsync(Stop);
        await using var context = new NpgsqlCommand($"SELECT set_config('kerass.presented_hash', '{Convert.ToHexString(code.Hash())}', true)", connection);
        await context.ExecuteNonQueryAsync(Stop);
        await using var expire = new NpgsqlCommand("UPDATE enrollment_codes SET expires_at = now()", connection);
        Assert.Equal(1, await expire.ExecuteNonQueryAsync(Stop));
        await transaction.CommitAsync(Stop);
    }

    private static async Task<string> OkAsync(params string[] args)
    {
        var (code, output, error) = await RunCliAsync(AsAdmin, redirected: false, args);
        Assert.Equal((AdminCli.Done, ""), (code, error));
        return output;
    }

    private static async Task<(int Code, string Output, string Error)> RunCliAsync(NpgsqlDataSource account, bool redirected, params string[] args)
    {
        using var output = new StringWriter { NewLine = "\n" };
        using var error = new StringWriter { NewLine = "\n" };
        var code = await new AdminCli(account, output, error, redirected).RunAsync(args, Stop);
        return (code, output.ToString(), error.ToString());
    }

    private static string CodeIn(string text) => CodePattern.Match(text).Value;

    private static string IdIn(string text) => IdPattern.Match(text).Value;

    private static string LineWith(string id, string text) => Assert.Single(text.Split('\n'), line => line.StartsWith(id, StringComparison.Ordinal));
}
