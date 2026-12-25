using System.Security.Cryptography;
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
        Assert.Equal(["0001_initial.sql", "0002_identity.sql", "0003_incidents.sql", "0004_tickets.sql", "0005_itsm_pause.sql", "0006_retention.sql"],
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
    public async Task La_credencial_y_la_auditoria_anteriores_siguen_iguales()
    {
        Assert.Equal(Previous, await AuthenticateAsync(SHA256.HashData("credencial anterior"u8)));
        Assert.Equal("kerass_admin|code.issued,kerass_api|device.enrolled", await ReadAsync<string>(AsAdmin, Previous,
            "SELECT string_agg(actor || '|' || action, ',' ORDER BY id) FROM audit_log WHERE device_id = $1", Previous.DeviceId));
    }

    // Una organización que ya enviaba antes de la 0005 queda en pausa.
    [Fact]
    public async Task La_actualizacion_pone_en_pausa_lo_que_estaba_activo() =>
        Assert.Equal("initial true", await ReadAsync<string>(AsAdmin, new(new("00000000-0000-4000-8000-0000000000a2"), Guid.Empty),
            "SELECT concat_ws(' ', pause_reason, (paused_at IS NOT NULL AND resumed_at IS NULL)::text) FROM itsm_status"));

    // De ese equipo no consta cuál es el último informe: por prudencia, no se borra ninguno aunque sea antiguo.
    [Fact]
    public async Task La_limpieza_no_toca_un_equipo_sin_ultimo_estado()
    {
        await RunAsync(AsSuperuser, null, "UPDATE reports SET received_at = now() - interval '2 years' WHERE organization_id = $1", Previous.OrganizationId);

        Assert.Equal(new CleaningResult(0, 0, 0), await new DataRetention(AsAdmin).CleanAsync(Previous.OrganizationId, TestContext.Current.CancellationToken));
        await Los_datos_anteriores_siguen_iguales();
    }

    // Los informes anteriores no abren incidencias por su cuenta: se empieza con el siguiente que llegue.
    [Fact]
    public async Task La_actualizacion_no_crea_incidencias_ni_tickets()
    {
        foreach (var table in new[] { "device_status", "incidents", "tickets", "itsm_status" })
        {
            Assert.Equal(0L, await ReadAsync<long>(AsAdmin, Previous, $"SELECT count(*) FROM {table}"));
        }
    }
}
