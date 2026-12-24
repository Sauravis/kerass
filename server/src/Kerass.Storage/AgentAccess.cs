using Npgsql;

namespace Kerass.Storage;

public enum EnrollResult
{
    Enrolled,
    // El código no existe, ya se usó, se canceló o caducó. No se distingue.
    Rejected,
    // Esa instalación ya pertenece a otra ficha de la organización. El código no se gasta (D-44).
    InstallationInUse,
}

// Alta y autenticación de los equipos, con la cuenta kerass_api: solo puede llamar a dos funciones de la base (D-43).
public sealed class AgentAccess(NpgsqlDataSource database)
{
    // Todo o nada: la función usa el código, sustituye la credencial anterior y lo anota en la auditoría.
    public async Task<EnrollResult> EnrollAsync(byte[] codeHash, Guid installationId, byte[] credentialHash, CancellationToken cancellation)
    {
        await using var connection = await database.OpenConnectionAsync(cancellation);
        await using var transaction = await connection.BeginTransactionAsync(cancellation);
        try
        {
            await using var command = new NpgsqlCommand("SELECT count(*) FROM enroll_device($1, $2, $3)", connection);
            command.Parameters.Add(new() { Value = codeHash });
            command.Parameters.Add(new() { Value = installationId });
            command.Parameters.Add(new() { Value = credentialHash });
            var enrolled = (long)(await command.ExecuteScalarAsync(cancellation))! == 1;
            await transaction.CommitAsync(cancellation);
            return enrolled ? EnrollResult.Enrolled : EnrollResult.Rejected;
        }
        catch (PostgresException error) when (error is { SqlState: PostgresErrorCodes.UniqueViolation, TableName: "devices" })
        {
            return EnrollResult.InstallationInUse;
        }
    }

    // De qué equipo es la credencial, o null si no existe o está revocada. Se pregunta siempre a la base, sin recordar nada.
    public async Task<DeviceIdentity?> AuthenticateAsync(byte[] credentialHash, CancellationToken cancellation)
    {
        await using var connection = await database.OpenConnectionAsync(cancellation);
        return await AuthenticateAsync(connection, credentialHash, cancellation);
    }

    internal static async Task<DeviceIdentity?> AuthenticateAsync(NpgsqlConnection connection, byte[] credentialHash, CancellationToken cancellation)
    {
        await using var command = new NpgsqlCommand("SELECT organization, device FROM authenticate_agent($1)", connection);
        command.Parameters.Add(new() { Value = credentialHash });
        await using var reader = await command.ExecuteReaderAsync(cancellation);
        return await reader.ReadAsync(cancellation) ? new(reader.GetGuid(0), reader.GetGuid(1)) : null;
    }
}
