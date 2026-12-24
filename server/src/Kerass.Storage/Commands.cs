using Npgsql;

namespace Kerass.Storage;

// Órdenes SQL con parámetros, sobre una conexión abierta.
internal sealed class Commands(NpgsqlConnection connection, CancellationToken cancellation)
{
    // Quién pregunta. El "true" final limita los valores a esta transacción: la conexión se reutiliza
    // y no debe recordar al anterior.
    public Task<int> ActAsAsync(Guid organization, Guid? device) => ExecuteAsync(
        "SELECT set_config('kerass.organization_id', $1, true), set_config('kerass.device_id', $2, true)",
        organization.ToString(), device?.ToString() ?? "");

    public async Task<int> ExecuteAsync(string sql, params object?[] values)
    {
        await using var command = Create(sql, values);
        return await command.ExecuteNonQueryAsync(cancellation);
    }

    public async Task<List<T>> ReadAsync<T>(string sql, Func<NpgsqlDataReader, T> convert, params object?[] values)
    {
        await using var command = Create(sql, values);
        await using var reader = await command.ExecuteReaderAsync(cancellation);
        var rows = new List<T>();
        while (await reader.ReadAsync(cancellation)) { rows.Add(convert(reader)); }
        return rows;
    }

    private NpgsqlCommand Create(string sql, object?[] values)
    {
        var command = new NpgsqlCommand(sql, connection);
        foreach (var value in values) { command.Parameters.Add(new() { Value = value ?? DBNull.Value }); }
        return command;
    }
}
