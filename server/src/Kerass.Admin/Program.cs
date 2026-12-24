using Npgsql;

namespace Kerass.Admin;

internal static class Program
{
    private static async Task<int> Main(string[] args)
    {
        // No necesita la base de datos, y su contenedor no la alcanza.
        if (args is ["itsm", "check"]) { return await ItsmCheck.RunAsync(key => Environment.GetEnvironmentVariable("Itsm__" + key), Console.Out, Console.Error, CancellationToken.None); }
        var connection = Environment.GetEnvironmentVariable("ConnectionStrings__Kerass");
        if (string.IsNullOrEmpty(connection))
        {
            await Console.Error.WriteLineAsync("Falta la conexión: ejecuta la herramienta con Docker Compose.");
            return AdminCli.Unavailable;
        }
        await using var database = NpgsqlDataSource.Create(connection);
        return await new AdminCli(database, Console.Out, Console.Error, Console.IsOutputRedirected).RunAsync(args, CancellationToken.None);
    }
}
