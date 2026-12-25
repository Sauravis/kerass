using System.Text;
using Kerass.Storage;
using Npgsql;
using Xunit;

namespace Kerass.IntegrationTests;

// PostgreSQL real y desechable. Cada prueba crea sus propias organizaciones: no hace falta vaciarlo ni molestan entre sí.
internal static class TestDatabase
{
    private static readonly string Host = Environment.GetEnvironmentVariable("KERASS_TEST_DB_HOST")
        ?? throw new InvalidOperationException("Falta KERASS_TEST_DB_HOST: ejecuta las pruebas con Docker Compose.");

    public static readonly NpgsqlDataSource AsOwner = NpgsqlDataSource.Create(Connect("kerass_owner", "prueba-propietaria"));
    public static readonly NpgsqlDataSource AsApi = NpgsqlDataSource.Create(ApiConnection);
    public static readonly NpgsqlDataSource AsAdmin = NpgsqlDataSource.Create(Connect("kerass_admin", "prueba-administracion"));
    // Solo para poner fechas antiguas: ninguna cuenta de KERASS puede elegir la hora de recepción ni la de la auditoría.
    public static readonly NpgsqlDataSource AsSuperuser = NpgsqlDataSource.Create(Connect("postgres", "prueba-superusuario", pool: 2));

    public static string ApiConnection => Connect("kerass_api", "prueba-api");

    private static CancellationToken Stop => TestContext.Current.CancellationToken;

    public static string Connect(string user, string password, string? host = null, int pool = 5) =>
        $"Host={host ?? Host};Database=kerass;Username={user};Password={password};Maximum Pool Size={pool};Timeout=10;GSS Encryption Mode=Disable";

    public static async Task<DeviceIdentity> NewDeviceAsync(Guid? organization = null)
    {
        var device = new DeviceIdentity(organization ?? Guid.NewGuid(), Guid.NewGuid());
        if (organization is null) { await RunAsync(AsAdmin, device, "INSERT INTO organizations (id, name) VALUES ($1, 'Ficticia')", device.OrganizationId); }
        await RunAsync(AsAdmin, device, "INSERT INTO devices (id, organization_id, alias) VALUES ($1, $2, 'Puesto ficticio')", device.DeviceId, device.OrganizationId);
        return device;
    }

    // Un equipo dado de alta, con la credencial en claro: solo existe en estas pruebas.
    public static async Task<Agent> NewAgentAsync(Guid? organization = null) => await EnrollAsync(await NewDeviceAsync(organization));

    public static async Task<Agent> EnrollAsync(DeviceIdentity device)
    {
        var (installation, credential) = (Guid.NewGuid(), Secret.NewAgentCredential());
        Assert.Equal(device, await EnrollAsync(await NewCodeAsync(device), installation, credential.Hash()));
        return new(device, installation, credential);
    }

    public static async Task<byte[]> NewCodeAsync(DeviceIdentity device) =>
        (await new DeviceAdministration(AsAdmin).IssueCodeAsync(device.OrganizationId, device.DeviceId, Stop)).Code.Hash();

    // Las funciones de la base, sin pasar por el programa. Devuelve null si el código o la credencial no sirven.
    public static Task<DeviceIdentity?> EnrollAsync(byte[] code, Guid installation, byte[] secret, NpgsqlDataSource? account = null) =>
        IdentityAsync(account ?? AsApi, "SELECT organization, device FROM enroll_device($1, $2, $3)", code, installation, secret);

    public static Task<DeviceIdentity?> AuthenticateAsync(byte[] secret) =>
        IdentityAsync(AsApi, "SELECT organization, device FROM authenticate_agent($1)", secret);

    private static async Task<DeviceIdentity?> IdentityAsync(NpgsqlDataSource account, string sql, params object[] values)
    {
        await using var command = account.CreateCommand(sql);
        foreach (var value in values) { command.Parameters.Add(new() { Value = value }); }
        await using var reader = await command.ExecuteReaderAsync(Stop);
        return await reader.ReadAsync(Stop) ? new(reader.GetGuid(0), reader.GetGuid(1)) : null;
    }

    // Ejecuta una orden como una cuenta, indicando o no quién pregunta. Devuelve las filas afectadas.
    public static Task<int> RunAsync(NpgsqlDataSource account, DeviceIdentity? identity, string sql, params object[] values) =>
        InTransactionAsync(account, identity, sql, values, command => command.ExecuteNonQueryAsync(Stop));

    public static Task<T> ReadAsync<T>(NpgsqlDataSource account, DeviceIdentity? identity, string sql, params object[] values) =>
        InTransactionAsync(account, identity, sql, values, async command => (T)(await command.ExecuteScalarAsync(Stop))!);

    // El código de error de PostgreSQL, o null si la orden se ha admitido.
    public static async Task<string?> ErrorOfAsync(NpgsqlDataSource account, DeviceIdentity? identity, string sql, params object[] values)
    {
        try
        {
            await RunAsync(account, identity, sql, values);
            return null;
        }
        catch (PostgresException error) { return error.SqlState; }
    }

    private static async Task<T> InTransactionAsync<T>(
        NpgsqlDataSource account, DeviceIdentity? identity, string sql, object[] values, Func<NpgsqlCommand, Task<T>> run)
    {
        await using var connection = await account.OpenConnectionAsync(Stop);
        await using var transaction = await connection.BeginTransactionAsync(Stop);
        if (identity is not null)
        {
            await using var set = new NpgsqlCommand(
                "SELECT set_config('kerass.organization_id', $1, true), set_config('kerass.device_id', $2, true)", connection);
            set.Parameters.Add(new() { Value = identity.OrganizationId.ToString() });
            set.Parameters.Add(new() { Value = identity.DeviceId.ToString() });
            await set.ExecuteNonQueryAsync(Stop);
        }
        await using var command = new NpgsqlCommand(sql, connection);
        foreach (var value in values) { command.Parameters.Add(new() { Value = value }); }
        var result = await run(command);
        await transaction.CommitAsync(Stop);
        return result;
    }
}

internal sealed record Agent(DeviceIdentity Device, Guid Installation, Secret Credential)
{
    // Un ejemplo ficticio, con el identificador de esta instalación.
    public byte[] Report(string name = "report-ok") => Encoding.UTF8.GetBytes(Encoding.UTF8.GetString(Samples.Bytes("examples", name))
        .Replace("11111111-1111-4111-8111-111111111111", Installation.ToString(), StringComparison.Ordinal));
}
