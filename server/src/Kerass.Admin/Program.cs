using Npgsql;

namespace Kerass.Admin;

internal static class Program
{
    private static async Task<int> Main(string[] args)
    {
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
