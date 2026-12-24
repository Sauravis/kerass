using System.Globalization;
using System.Text;
using Npgsql;

namespace Kerass.Storage;

public sealed record OrganizationSummary(Guid Id, string Name, DateTime CreatedAt);

public enum DeviceState { NotEnrolled, CodePending, Active, Revoked }

// CodeExpiresAt: hay un código vigente. También puede haberlo con el equipo activo, si se va a renovar.
public sealed record DeviceSummary(Guid Id, string Alias, DateTime CreatedAt, DeviceState State, DateTime? CodeExpiresAt);

// ReplacesCredential: el equipo ya tiene una credencial, que servirá hasta que se use este código.
public sealed record IssuedCode(Secret Code, string Alias, DateTime ExpiresAt, bool ReplacesCredential);

public sealed record AuditEntry(DateTime OccurredAt, string Actor, string Action, Guid? DeviceId);

// Organizaciones, equipos y su acceso, con la cuenta kerass_admin (D-44).
public sealed class DeviceAdministration(NpgsqlDataSource database) : AdminOperations(database)
{
    // Sin caracteres de control ni invisibles: al listarlo podría alterar la terminal o parecer otro nombre.
    public static bool IsValidName(string name) =>
        name.Length is > 0 and <= 100 && name.Trim().Length == name.Length && name.EnumerateRunes().All(rune => rune != Rune.ReplacementChar
            && Rune.GetUnicodeCategory(rune) is not (UnicodeCategory.Control or UnicodeCategory.Format
                or UnicodeCategory.LineSeparator or UnicodeCategory.ParagraphSeparator));

    public Task<Guid> CreateOrganizationAsync(string name, CancellationToken cancellation)
    {
        RequireName(name);
        var id = Guid.NewGuid();
        return InTransactionAsync(id, async run =>
        {
            await run.ExecuteAsync("INSERT INTO organizations (id, name) VALUES ($1, $2)", id, name);
            await AuditAsync(run, id, null, "organization.created");
            return id;
        }, cancellation);
    }

    public Task<List<OrganizationSummary>> ListOrganizationsAsync(CancellationToken cancellation) =>
        InTransactionAsync(null, run => run.ReadAsync("SELECT id, name, created_at FROM organizations ORDER BY created_at, id",
            row => new OrganizationSummary(row.GetGuid(0), row.GetString(1), row.GetDateTime(2))), cancellation);

    public Task<Guid> CreateDeviceAsync(Guid organization, string alias, CancellationToken cancellation)
    {
        RequireName(alias);
        return InTransactionAsync(organization, async run =>
        {
            await RequireOrganizationAsync(run, organization);
            var id = Guid.NewGuid();
            await run.ExecuteAsync("INSERT INTO devices (id, organization_id, alias) VALUES ($1, $2, $3)", id, organization, alias);
            await AuditAsync(run, organization, id, "device.created");
            return id;
        }, cancellation);
    }

    public Task<List<DeviceSummary>> ListDevicesAsync(Guid organization, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            await RequireOrganizationAsync(run, organization);
            return await run.ReadAsync(
                """
                SELECT d.id, d.alias, d.created_at,
                    EXISTS (SELECT 1 FROM agent_credentials c WHERE c.organization_id = d.organization_id AND c.device_id = d.id AND c.revoked_at IS NULL),
                    EXISTS (SELECT 1 FROM agent_credentials c WHERE c.organization_id = d.organization_id AND c.device_id = d.id),
                    (SELECT e.expires_at FROM enrollment_codes e WHERE e.organization_id = d.organization_id AND e.device_id = d.id
                        AND e.used_at IS NULL AND e.cancelled_at IS NULL AND e.expires_at > now())
                FROM devices d WHERE d.organization_id = $1 ORDER BY d.created_at, d.id
                """, ToDevice, organization);
        }, cancellation);

    // Anula el código anterior, si quedaba alguno abierto. La credencial vigente no cambia hasta que se use el nuevo.
    public Task<IssuedCode> IssueCodeAsync(Guid organization, Guid device, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            var alias = await LockDeviceAsync(run, organization, device);
            await CancelCodesAsync(run, organization, device);

            var code = Secret.NewEnrollmentCode();
            var expiresAt = (await run.ReadAsync(
                "INSERT INTO enrollment_codes (organization_id, device_id, code_hash) VALUES ($1, $2, $3) RETURNING expires_at",
                row => row.GetDateTime(0), organization, device, code.Hash())).Single();
            var active = await run.ReadAsync(
                "SELECT id FROM agent_credentials WHERE organization_id = $1 AND device_id = $2 AND revoked_at IS NULL",
                row => row.GetGuid(0), organization, device);
            await AuditAsync(run, organization, device, "code.issued");
            return new IssuedCode(code, alias, expiresAt, active.Count > 0);
        }, cancellation);

    // Quita el acceso por completo: también el código pendiente, que permitiría recuperarlo. Devuelve false si no había nada que quitar.
    public Task<bool> RevokeAsync(Guid organization, Guid device, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            await LockDeviceAsync(run, organization, device);
            var changes = await CancelCodesAsync(run, organization, device);
            changes += await run.ExecuteAsync(
                "UPDATE agent_credentials SET revoked_at = clock_timestamp() WHERE organization_id = $1 AND device_id = $2 AND revoked_at IS NULL",
                organization, device);
            if (changes > 0) { await AuditAsync(run, organization, device, "device.revoked"); }
            return changes > 0;
        }, cancellation);

    // Lo más reciente, primero.
    public Task<List<AuditEntry>> ListAuditAsync(Guid organization, int limit, CancellationToken cancellation) =>
        InTransactionAsync(organization, async run =>
        {
            await RequireOrganizationAsync(run, organization);
            return await run.ReadAsync(
                "SELECT occurred_at, actor, action, device_id FROM audit_log WHERE organization_id = $1 ORDER BY id DESC LIMIT $2",
                row => new AuditEntry(row.GetDateTime(0), row.GetString(1), row.GetString(2), row.IsDBNull(3) ? null : row.GetGuid(3)),
                organization, limit);
        }, cancellation);

    private static DeviceSummary ToDevice(NpgsqlDataReader row)
    {
        var (active, enrolledBefore) = (row.GetBoolean(3), row.GetBoolean(4));
        DateTime? codeExpiresAt = row.IsDBNull(5) ? null : row.GetDateTime(5);
        var state = active ? DeviceState.Active
            : codeExpiresAt is not null ? DeviceState.CodePending
            : enrolledBefore ? DeviceState.Revoked
            : DeviceState.NotEnrolled;
        return new(row.GetGuid(0), row.GetString(1), row.GetDateTime(2), state, codeExpiresAt);
    }

    private static void RequireName(string name)
    {
        if (!IsValidName(name)) { throw new ArgumentException("El nombre no es válido.", nameof(name)); }
    }

    private static Task<int> CancelCodesAsync(Commands run, Guid organization, Guid device) => run.ExecuteAsync(
        "UPDATE enrollment_codes SET cancelled_at = clock_timestamp() WHERE organization_id = $1 AND device_id = $2 AND used_at IS NULL AND cancelled_at IS NULL",
        organization, device);
}
