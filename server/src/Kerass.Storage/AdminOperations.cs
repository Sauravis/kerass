using Npgsql;

namespace Kerass.Storage;

// La organización, el equipo u otro dato no existen. No distingue si pertenecen a otra organización.
public sealed class NotFoundException(string message) : Exception(message);

// Lo común a las operaciones de la cuenta kerass_admin (D-44).
// Cada cambio y su entrada de auditoría van en la misma transacción: o se hacen los dos o ninguno.
public abstract class AdminOperations
{
    private readonly NpgsqlDataSource _database;

    private protected AdminOperations(NpgsqlDataSource database) => _database = database;

    private protected async Task<T> InTransactionAsync<T>(Guid? organization, Func<Commands, Task<T>> work, CancellationToken cancellation)
    {
        await using var connection = await _database.OpenConnectionAsync(cancellation);
        await using var transaction = await connection.BeginTransactionAsync(cancellation);
        var run = new Commands(connection, cancellation);
        if (organization is { } id) { await run.ActAsAsync(id, null); }
        var result = await work(run);
        // Sin llegar aquí, todo se deshace.
        await transaction.CommitAsync(cancellation);
        return result;
    }

    private protected static async Task RequireOrganizationAsync(Commands run, Guid organization)
    {
        var found = await run.ReadAsync("SELECT id FROM organizations WHERE id = $1", row => row.GetGuid(0), organization);
        if (found.Count == 0) { throw new NotFoundException("No existe esa organización."); }
    }

    // Siempre lo primero: el alta también bloquea la ficha antes que nada, así que no se cruzan (D-44).
    private protected static async Task<string> LockDeviceAsync(Commands run, Guid organization, Guid device)
    {
        var found = await run.ReadAsync("SELECT alias FROM devices WHERE organization_id = $1 AND id = $2 FOR UPDATE", row => row.GetString(0), organization, device);
        return found.Count == 1 ? found[0] : throw new NotFoundException("No existe ese equipo en esa organización.");
    }

    // La cuenta y la hora las pone la base de datos.
    private protected static Task<int> AuditAsync(Commands run, Guid organization, Guid? device, string action) => run.ExecuteAsync(
        "INSERT INTO audit_log (organization_id, device_id, action) VALUES ($1, $2, $3)", organization, device, action);
}
