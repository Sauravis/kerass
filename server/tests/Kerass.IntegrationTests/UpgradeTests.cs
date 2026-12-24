using Kerass.Storage;
using Xunit;
using static Kerass.IntegrationTests.TestDatabase;

namespace Kerass.IntegrationTests;

// deploy/db/tests/migrate-with-data.sh añadió estos datos ficticios entre la primera migración y las siguientes.
public sealed class UpgradeTests
{
    private static readonly DeviceIdentity Previous =
        new(new("00000000-0000-4000-8000-0000000000a1"), new("00000000-0000-4000-8000-0000000000d1"));

    [Fact]
    public async Task Cada_migracion_consta_una_sola_vez() =>
        Assert.Equal(["0001_initial.sql", "0002_identity.sql"],
            await ReadAsync<string[]>(AsOwner, null, "SELECT array_agg(name ORDER BY name) FROM schema_migrations"));

    [Fact]
    public async Task Los_datos_anteriores_siguen_iguales()
    {
        Assert.Equal("Anterior|2026-01-01", await ReadAsync<string>(AsAdmin, Previous,
            "SELECT name || '|' || (created_at AT TIME ZONE 'UTC')::date FROM organizations WHERE id = $1", Previous.OrganizationId));
        Assert.Equal("Puesto anterior|00000000-0000-4000-8000-0000000000e1|2026-01-02", await ReadAsync<string>(AsAdmin, Previous,
            "SELECT string_agg(alias || '|' || installation_id || '|' || (created_at AT TIME ZONE 'UTC')::date, ';') FROM devices"));
        Assert.Equal("00000000-0000-4000-8000-0000000000f1|true|1.0|2026-01-03|ok|{\"dato\": 1}", await ReadAsync<string>(AsApi, Previous,
            "SELECT string_agg(concat_ws('|', report_id, (content_hash = sha256('anterior'))::text, schema_version, (collected_at AT TIME ZONE 'UTC')::date, overall_status, body), ';') FROM reports"));
    }

    [Fact]
    public async Task Los_equipos_anteriores_no_reciben_acceso_ni_entradas_de_auditoria()
    {
        foreach (var table in new[] { "enrollment_codes", "agent_credentials", "audit_log" })
        {
            Assert.Equal(0L, await ReadAsync<long>(AsAdmin, Previous, $"SELECT count(*) FROM {table}"));
        }
    }
}
