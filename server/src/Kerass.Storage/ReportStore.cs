using System.Security.Cryptography;
using Kerass.Core;
using Npgsql;
using NpgsqlTypes;

namespace Kerass.Storage;

// Equipo que envía. Debe salir de su credencial, nunca del informe: quien lo escribe podría mentir.
public sealed record DeviceIdentity(Guid OrganizationId, Guid DeviceId);

public enum SaveResult
{
    Saved,
    // Ya estaba, con los mismos bytes: es un reenvío.
    AlreadySaved,
    // Mismo identificador con otro contenido. Se conserva el primero.
    Conflict,
}

// Guarda informes en PostgreSQL. La API todavía no lo usa: falta identificar a los equipos (entrega 4).
public sealed class ReportStore(NpgsqlDataSource database)
{
    public async Task<SaveResult> SaveAsync(
        DeviceIdentity device, ReadOnlyMemory<byte> json, ValidationResult validation, CancellationToken cancellation)
    {
        if (!validation.IsValid) { throw new ArgumentException("Solo se guardan informes válidos.", nameof(validation)); }

        var hash = SHA256.HashData(json.Span);
        await using var connection = await database.OpenConnectionAsync(cancellation);
        await using var transaction = await connection.BeginTransactionAsync(cancellation);

        await SetIdentityAsync(connection, device, cancellation);
        var result = SaveResult.Saved;
        if (!await InsertAsync(connection, device, hash, json, cancellation))
        {
            var saved = await ReadHashAsync(connection, device, json, cancellation);
            result = saved.AsSpan().SequenceEqual(hash) ? SaveResult.AlreadySaved : SaveResult.Conflict;
        }

        // Sin llegar aquí, todo se deshace.
        await transaction.CommitAsync(cancellation);
        return result;
    }

    // El "true" final limita los valores a esta transacción: la conexión se reutiliza y no debe recordar al equipo anterior.
    private static async Task SetIdentityAsync(NpgsqlConnection connection, DeviceIdentity device, CancellationToken cancellation)
    {
        await using var command = new NpgsqlCommand(
            "SELECT set_config('kerass.organization_id', $1, true), set_config('kerass.device_id', $2, true)", connection);
        command.Parameters.Add(new() { Value = device.OrganizationId.ToString() });
        command.Parameters.Add(new() { Value = device.DeviceId.ToString() });
        await command.ExecuteNonQueryAsync(cancellation);
    }

    // La clave única decide en un solo paso, también entre envíos simultáneos: el segundo espera a que termine el primero.
    private static async Task<bool> InsertAsync(
        NpgsqlConnection connection, DeviceIdentity device, byte[] hash, ReadOnlyMemory<byte> json, CancellationToken cancellation)
    {
        await using var command = new NpgsqlCommand(
            """
            INSERT INTO reports (organization_id, device_id, report_id, content_hash, schema_version, collected_at, overall_status, body)
            SELECT $1, $2, (body->>'report_id')::uuid, $4, body->>'schema_version', (body->>'collected_at')::timestamptz, body->>'overall_status', body
            FROM (SELECT $3::jsonb AS body) AS received
            ON CONFLICT (organization_id, device_id, report_id) DO NOTHING
            """, connection);
        AddKey(command, device, json);
        command.Parameters.Add(new() { Value = hash });
        return await command.ExecuteNonQueryAsync(cancellation) == 1;
    }

    private static async Task<byte[]> ReadHashAsync(
        NpgsqlConnection connection, DeviceIdentity device, ReadOnlyMemory<byte> json, CancellationToken cancellation)
    {
        await using var command = new NpgsqlCommand(
            "SELECT content_hash FROM reports WHERE organization_id = $1 AND device_id = $2 AND report_id = ($3::jsonb->>'report_id')::uuid", connection);
        AddKey(command, device, json);
        return (byte[]?)await command.ExecuteScalarAsync(cancellation)
            ?? throw new InvalidOperationException("El informe se ha borrado mientras se comprobaba.");
    }

    private static void AddKey(NpgsqlCommand command, DeviceIdentity device, ReadOnlyMemory<byte> json)
    {
        command.Parameters.Add(new() { Value = device.OrganizationId });
        command.Parameters.Add(new() { Value = device.DeviceId });
        command.Parameters.Add(new() { Value = json.ToArray(), NpgsqlDbType = NpgsqlDbType.Jsonb });
    }
}
