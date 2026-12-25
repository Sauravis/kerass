using System.Globalization;
using Kerass.Storage;
using Npgsql;

namespace Kerass.Admin;

// Interpreta una orden, la ejecuta y muestra el resultado. Los mensajes de error son propios: nunca repiten los de PostgreSQL ni lo escrito.
public sealed class AdminCli(NpgsqlDataSource database, TextWriter output, TextWriter error, bool outputIsRedirected)
{
    public const int Done = 0;
    public const int Rejected = 1;
    public const int BadUsage = 2;
    public const int Unavailable = 3;

    private const int DefaultLimit = 50;
    private const int MaxLimit = 500;

    private const string Help =
        """
        Órdenes:
          organization create --name <nombre>
          organization list
          device create --organization <id> --alias <puesto>
          device list   --organization <id>
          device enroll --organization <id> --device <id>    Muestra un código de alta, una sola vez
          device revoke --organization <id> --device <id>    Quita el acceso y anula el código pendiente
          device status --organization <id>                  Último estado de cada equipo
          report list   --organization <id> --device <id> [--limit <1-500>]   Últimos informes recibidos, sin su contenido
          audit list    --organization <id> [--limit <1-500>]
          data status                                        Cuánto hay guardado y cuánto ha superado su plazo
          data clean    [--organization <id>]                Borra lo que ha superado su plazo; sin opciones, en todas
          incident list  --organization <id> [--limit <1-500>]
          incident close --organization <id> --incident <id>  Cierra lo que ningún informe puede cerrar
          ticket list    --organization <id> [--limit <1-500>]
          ticket retry   --organization <id> --ticket <id>    Repite un envío fallido
          itsm status    --organization <id>                  Estado de la cola de tickets
          ticket show    --organization <id> --ticket <id>    Muestra el texto que se enviaría
          ticket release --organization <id> --ticket <id>    Autoriza un encargo retenido, tras revisarlo
          itsm check                                          Comprueba la conexión sin crear nada
          itsm pause     --organization <id>                  Detiene el envío
          itsm resume    --organization <id>                  Reanuda el envío; lo acumulado queda retenido

        El alias describe el puesto ("Recepción 2"), no a la persona.
        """;

    private readonly DeviceAdministration _administration = new(database);
    private readonly IncidentAdministration _incidents = new(database);
    private readonly ReportAdministration _reports = new(database);
    private readonly DataRetention _retention = new(database);

    public async Task<int> RunAsync(string[] args, CancellationToken cancellation)
    {
        try
        {
            if (args is [] or ["help"] or ["--help"])
            {
                await output.WriteLineAsync(Help);
                return args is [] ? BadUsage : Done;
            }
            return await ExecuteAsync(args, cancellation);
        }
        catch (UsageException exception) { return await FailAsync(BadUsage, exception.Message + " Usa --help para ver las órdenes."); }
        catch (NotFoundException exception) { return await FailAsync(Rejected, exception.Message); }
        catch (PostgresException exception) when (exception.SqlState is PostgresErrorCodes.UndefinedTable or PostgresErrorCodes.UndefinedColumn or PostgresErrorCodes.UndefinedFunction or PostgresErrorCodes.InsufficientPrivilege)
        {
            return await FailAsync(Unavailable, "La base de datos no tiene la estructura esperada. Puede que falten migraciones.");
        }
        catch (PostgresException exception) when (exception.SqlState is PostgresErrorCodes.LockNotAvailable or PostgresErrorCodes.QueryCanceled)
        {
            return await FailAsync(Unavailable, "La base de datos está ocupada. No se ha cambiado nada; inténtalo de nuevo.");
        }
        catch (PostgresException exception) { return await FailAsync(Unavailable, $"La base de datos ha rechazado la operación (código {exception.SqlState})."); }
        // Si se corta justo al confirmar, no se sabe si llegó a guardarse.
        catch (Exception exception) when (exception is NpgsqlException or TimeoutException)
        {
            return await FailAsync(Unavailable, "No se puede conectar con la base de datos, o se ha cortado la conexión. Comprueba el resultado antes de repetir un cambio.");
        }
    }

    private Task<int> ExecuteAsync(string[] args, CancellationToken cancellation)
    {
        var command = string.Join(' ', args.Take(2));
        var options = new Options(args.Skip(2).ToArray());
        return command switch
        {
            "organization create" => CreateOrganizationAsync(options.Only("--name"), cancellation),
            "organization list" => ListOrganizationsAsync(options.Only(), cancellation),
            "device create" => CreateDeviceAsync(options.Only("--organization", "--alias"), cancellation),
            "device list" => ListDevicesAsync(options.Only("--organization"), cancellation),
            "device enroll" => EnrollAsync(options.Only("--organization", "--device"), cancellation),
            "device revoke" => RevokeAsync(options.Only("--organization", "--device"), cancellation),
            "device status" => ListStatusAsync(options.Only("--organization"), cancellation),
            "report list" => ListReportsAsync(options.Only("--organization", "--device", "--limit"), cancellation),
            "audit list" => ListAuditAsync(options.Only("--organization", "--limit"), cancellation),
            "data status" => ShowRetentionAsync(options.Only(), cancellation),
            "data clean" => CleanAsync(options.Only("--organization"), cancellation),
            "incident list" => ListIncidentsAsync(options.Only("--organization", "--limit"), cancellation),
            "incident close" => CloseIncidentAsync(options.Only("--organization", "--incident"), cancellation),
            "ticket list" => ListTicketsAsync(options.Only("--organization", "--limit"), cancellation),
            "ticket retry" => RetryTicketAsync(options.Only("--organization", "--ticket"), cancellation),
            "ticket show" => ShowTicketAsync(options.Only("--organization", "--ticket"), cancellation),
            "ticket release" => ReleaseTicketAsync(options.Only("--organization", "--ticket"), cancellation),
            "itsm pause" => PauseAsync(options.Only("--organization"), cancellation),
            "itsm status" => ShowQueueAsync(options.Only("--organization"), cancellation),
            "itsm resume" => ResumeAsync(options.Only("--organization"), cancellation),
            _ => throw new UsageException("Esa orden no existe."),
        };
    }

    private async Task<int> CreateOrganizationAsync(Options options, CancellationToken cancellation)
    {
        var id = await _administration.CreateOrganizationAsync(options.Name("--name"), cancellation);
        await output.WriteLineAsync($"Organización creada: {id}");
        return Done;
    }

    private async Task<int> ListOrganizationsAsync(Options _, CancellationToken cancellation)
    {
        var organizations = await _administration.ListOrganizationsAsync(cancellation);
        return await TableAsync("No hay organizaciones.", ["ID", "CREADA (UTC)", "NOMBRE"],
            organizations.Select(item => new[] { item.Id.ToString(), Date(item.CreatedAt), item.Name }));
    }

    private async Task<int> CreateDeviceAsync(Options options, CancellationToken cancellation)
    {
        var id = await _administration.CreateDeviceAsync(options.Id("--organization"), options.Name("--alias"), cancellation);
        await output.WriteLineAsync($"Equipo creado: {id}");
        return Done;
    }

    private async Task<int> ListDevicesAsync(Options options, CancellationToken cancellation)
    {
        var devices = await _administration.ListDevicesAsync(options.Id("--organization"), cancellation);
        return await TableAsync("No hay equipos en esa organización.", ["ID", "CREADO (UTC)", "ESTADO", "CÓDIGO VÁLIDO HASTA (UTC)", "ALIAS"],
            devices.Select(item => new[] { item.Id.ToString(), Date(item.CreatedAt), Describe(item.State), item.CodeExpiresAt is { } until ? Date(until) : "-", item.Alias }));
    }

    private async Task<int> EnrollAsync(Options options, CancellationToken cancellation)
    {
        var (organization, device) = (options.Id("--organization"), options.Id("--device"));
        // Antes de crear nada: en un archivo, el código quedaría guardado sin protección.
        if (outputIsRedirected) { return await FailAsync(Rejected, "El código solo se muestra en una terminal, no en un archivo ni a otro programa. No se ha creado ninguno."); }

        var issued = await _administration.IssueCodeAsync(organization, device, cancellation);
        await output.WriteLineAsync($"Código de alta para \"{issued.Alias}\". Sirve una sola vez, hasta el {Date(issued.ExpiresAt)} UTC (15 minutos).");
        if (issued.ReplacesCredential) { await output.WriteLineAsync("El equipo ya tiene acceso: su credencial actual servirá hasta que se use este código."); }
        await output.WriteLineAsync($"No se volverá a mostrar:\n\n{issued.Code.Reveal()}\n");
        return Done;
    }

    private async Task<int> RevokeAsync(Options options, CancellationToken cancellation)
    {
        var revoked = await _administration.RevokeAsync(options.Id("--organization"), options.Id("--device"), cancellation);
        await output.WriteLineAsync(revoked
            ? "Acceso retirado. El equipo necesitará un código nuevo para volver a conectarse."
            : "El equipo no tenía credencial ni código pendiente. No se ha cambiado nada.");
        return Done;
    }

    private async Task<int> ListStatusAsync(Options options, CancellationToken cancellation)
    {
        var devices = await _reports.ListStatusAsync(options.Id("--organization"), cancellation);
        return await TableAsync("No hay equipos en esa organización.", ["ID", "ÚLTIMO ESTADO", "HORA DEL INFORME (UTC)", "RECIBIDO (UTC)", "INCIDENCIAS ABIERTAS", "ALIAS"],
            devices.Select(item => new[] { item.Id.ToString(), item.LastStatus is { } status ? DescribeStatus(status) : "sin informes", Date(item.EffectiveAt), Date(item.ReceivedAt),
                item.OpenIncidents.ToString(CultureInfo.InvariantCulture), item.Alias }));
    }

    private async Task<int> ListReportsAsync(Options options, CancellationToken cancellation)
    {
        var reports = await _reports.ListReportsAsync(options.Id("--organization"), options.Id("--device"), Limit(options), cancellation);
        return await TableAsync("Ese equipo no ha enviado informes.", ["ID", "ESTADO", "HORA DEL EQUIPO (UTC)", "RECIBIDO (UTC)", "HORA FIABLE", "ACTUAL"],
            reports.Select(item => new[] { item.Id.ToString(), DescribeStatus(item.Status), Date(item.CollectedAt), Date(item.ReceivedAt),
                item.ClockTrusted ? "sí" : "no", item.Current ? "sí" : "-" }));
    }

    private async Task<int> ListAuditAsync(Options options, CancellationToken cancellation)
    {
        var entries = await _administration.ListAuditAsync(options.Id("--organization"), options.Number("--limit", DefaultLimit, MaxLimit), cancellation);
        return await TableAsync("No hay entradas en esa organización.", ["FECHA (UTC)", "CUENTA", "ACCIÓN", "EQUIPO"],
            entries.Select(item => new[] { Date(item.OccurredAt), item.Actor, item.Action, item.DeviceId?.ToString() ?? "-" }));
    }

    private async Task<int> ShowRetentionAsync(Options _, CancellationToken cancellation)
    {
        var rows = new List<string[]>();
        foreach (var organization in await _administration.ListOrganizationsAsync(cancellation))
        {
            var found = await _retention.SummarizeAsync(organization.Id, cancellation);
            rows.Add([organization.Id.ToString(), .. Numbers(found.Reports, found.WithContent, found.ToEmpty, found.ToDelete, found.AuditToDelete)]);
        }
        return await TableAsync("No hay organizaciones.", ["ORGANIZACIÓN", "INFORMES", "CON CONTENIDO", "POR VACIAR", "POR BORRAR", "AUDITORÍA POR BORRAR"], rows);
    }

    // Muestra cada organización al terminarla: si se interrumpe, se ve hasta dónde llegó.
    private async Task<int> CleanAsync(Options options, CancellationToken cancellation)
    {
        var organizations = options.Has("--organization") ? [options.Id("--organization")]
            : (await _administration.ListOrganizationsAsync(cancellation)).Select(item => item.Id).ToList();
        foreach (var organization in organizations)
        {
            var done = await _retention.CleanAsync(organization, cancellation);
            await output.WriteLineAsync($"{organization}: {done.Emptied} informes vaciados, {done.Deleted} borrados y {done.Audit} entradas de auditoría borradas.");
        }
        await output.WriteLineAsync("Limpieza terminada.");
        return Done;
    }

    private static IEnumerable<string> Numbers(params long[] values) => values.Select(value => value.ToString(CultureInfo.InvariantCulture));

    private async Task<int> ListIncidentsAsync(Options options, CancellationToken cancellation)
    {
        var incidents = await _incidents.ListIncidentsAsync(options.Id("--organization"), Limit(options), cancellation);
        return await TableAsync("No hay incidencias en esa organización.", ["ID", "ESTADO", "GRAVEDAD", "REGLA", "OBJETO", "ABIERTA (UTC)", "VISTA (UTC)", "EQUIPO"],
            incidents.Select(item => new[] { item.Id.ToString(), item.ResolvedBy switch { null => "abierta", "admin" => "cerrada a mano", _ => "resuelta" },
                item.Severity == "critical" ? "crítica" : "aviso", item.Rule, item.Target, Date(item.OpenedAt), Date(item.LastSeenAt), item.Alias }));
    }

    private async Task<int> CloseIncidentAsync(Options options, CancellationToken cancellation)
    {
        var closed = await _incidents.CloseIncidentAsync(options.Id("--organization"), options.Id("--incident"), cancellation);
        await output.WriteLineAsync(closed
            ? "Incidencia cerrada. Si el problema continúa, el próximo informe abrirá otra."
            : "La incidencia ya estaba cerrada. No se ha cambiado nada.");
        return Done;
    }

    private async Task<int> ListTicketsAsync(Options options, CancellationToken cancellation)
    {
        var tickets = await _incidents.ListTicketsAsync(options.Id("--organization"), Limit(options), cancellation);
        return await TableAsync("No hay tickets en esa organización.", ["ID", "REFERENCIA", "ESTADO", "INTENTOS", "ÚLTIMO ERROR", "PRÓXIMO INTENTO (UTC)", "TICKET", "EQUIPO"],
            tickets.Select(item => new[] { item.Id.ToString(), item.Reference, Describe(item), item.Attempts.ToString(CultureInfo.InvariantCulture),
                item.LastError ?? "-", Date(item.NextAttemptAt), item.ExternalId ?? "-", item.Alias }));
    }

    private async Task<int> RetryTicketAsync(Options options, CancellationToken cancellation)
    {
        var retried = await _incidents.RetryTicketAsync(options.Id("--organization"), options.Id("--ticket"), cancellation);
        await output.WriteLineAsync(retried
            ? "Se volverá a intentar. Antes se comprobará si el ticket ya existe."
            : "Ese envío no ha fallado. No se ha cambiado nada.");
        return Done;
    }

    private async Task<int> ShowTicketAsync(Options options, CancellationToken cancellation)
    {
        var ticket = await _incidents.ReadTicketAsync(options.Id("--organization"), options.Id("--ticket"), cancellation);
        await output.WriteLineAsync($"{ticket.Title}\n\n{ticket.Description}");
        return Done;
    }

    private async Task<int> ReleaseTicketAsync(Options options, CancellationToken cancellation)
    {
        var released = await _incidents.ReleaseTicketAsync(options.Id("--organization"), options.Id("--ticket"), cancellation);
        await output.WriteLineAsync(released
            ? "Encargo autorizado. Se enviará cuando el envío no esté en pausa."
            : "Ese encargo no está pendiente o ya se había autorizado. No se ha cambiado nada.");
        return Done;
    }

    private async Task<int> PauseAsync(Options options, CancellationToken cancellation)
    {
        var paused = await _incidents.PauseAsync(options.Id("--organization"), cancellation);
        await output.WriteLineAsync(paused ? "Envío en pausa. Si había uno en marcha, terminará en menos de un minuto." : "El envío ya estaba en pausa. No se ha cambiado nada.");
        return Done;
    }

    private async Task<int> ShowQueueAsync(Options options, CancellationToken cancellation)
    {
        var queue = await _incidents.ReadQueueAsync(options.Id("--organization"), cancellation);
        await output.WriteLineAsync(
            $"""
            Envío:              {(queue.PausedAt is { } since ? $"en pausa desde {Date(since)} UTC, por {queue.PauseReason}" : queue.Paused ? "en pausa, sin activar todavía" : "activo")}
            Pendientes:         {queue.Pending}
            Retenidos:          {queue.Held}
            Enviándose:         {queue.Sending}
            Enviados:           {queue.Sent}
            Fallidos:           {queue.Failed}
            Cancelados:         {queue.Cancelled}
            Pendiente antiguo:  {Date(queue.OldestPendingAt)}
            Fallos seguidos:    {queue.Failures}
            En espera hasta:    {Date(queue.WaitUntil)}
            Último envío:       {Date(queue.LastSuccessAt)}
            """);
        return Done;
    }

    private async Task<int> ResumeAsync(Options options, CancellationToken cancellation)
    {
        var resumed = await _incidents.ResumeAsync(options.Id("--organization"), cancellation);
        if (!resumed)
        {
            await output.WriteLineAsync("El envío no estaba en pausa. No se ha cambiado nada.");
            return Done;
        }
        var held = (await _incidents.ReadQueueAsync(options.Id("--organization"), cancellation)).Held;
        await output.WriteLineAsync("Envío reanudado para lo que llegue desde ahora." + (held == 0 ? "" : $" Hay {held} retenidos de antes: revísalos con ticket list y ticket show, y autorízalos con ticket release."));
        return Done;
    }

    private static int Limit(Options options) => options.Number("--limit", DefaultLimit, MaxLimit);

    private static string DescribeStatus(string status) => status switch
    {
        "ok" => "correcto",
        "warning" => "aviso",
        "critical" => "crítico",
        _ => throw new ArgumentOutOfRangeException(nameof(status)),
    };

    private static string Describe(TicketSummary ticket) => ticket.State switch
    {
        "pending" => ticket.Held ? "retenido" : "pendiente",
        "sending" => "enviándose",
        "sent" => ticket.Duplicated ? "enviado, duplicado" : "enviado",
        "failed" => "fallido",
        "cancelled" => "cancelado",
        _ => throw new ArgumentOutOfRangeException(nameof(ticket)),
    };

    private async Task<int> TableAsync(string whenEmpty, string[] headers, IEnumerable<string[]> content)
    {
        var rows = content.Prepend(headers).ToList();
        if (rows.Count == 1)
        {
            await output.WriteLineAsync(whenEmpty);
            return Done;
        }
        var widths = headers.Select((_, column) => rows.Max(row => row[column].Length)).ToArray();
        foreach (var row in rows) { await output.WriteLineAsync(string.Join("  ", row.Select((cell, column) => cell.PadRight(widths[column]))).TrimEnd()); }
        return Done;
    }

    private async Task<int> FailAsync(int code, string message)
    {
        await error.WriteLineAsync(message);
        return code;
    }

    private static string Date(DateTime? value) => value is { } date ? Date(date) : "-";

    private static string Date(DateTime value) => value.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);

    private static string Describe(DeviceState state) => state switch
    {
        DeviceState.NotEnrolled => "sin alta",
        DeviceState.CodePending => "código pendiente",
        DeviceState.Active => "activo",
        DeviceState.Revoked => "revocado",
        _ => throw new ArgumentOutOfRangeException(nameof(state)),
    };

    private sealed class UsageException(string message) : Exception(message);

    // Opciones en parejas: --nombre valor.
    private sealed class Options
    {
        private readonly Dictionary<string, string> _values = [];

        public Options(string[] args)
        {
            for (var index = 0; index < args.Length; index += 2)
            {
                if (!args[index].StartsWith("--", StringComparison.Ordinal) || index + 1 == args.Length) { throw new UsageException("Las opciones se escriben como --nombre valor."); }
                if (!_values.TryAdd(args[index], args[index + 1])) { throw new UsageException("Hay una opción repetida."); }
            }
        }

        public Options Only(params string[] allowed) =>
            _values.Keys.All(allowed.Contains) ? this : throw new UsageException("Esa orden no admite alguna de las opciones.");

        public bool Has(string option) => _values.ContainsKey(option);

        public Guid Id(string option) =>
            Guid.TryParseExact(Required(option), "D", out var id) ? id : throw new UsageException($"{option} debe ser un identificador como los que muestran las listas.");

        public string Name(string option)
        {
            var name = Required(option);
            return DeviceAdministration.IsValidName(name) ? name
                : throw new UsageException($"{option} debe tener entre 1 y 100 caracteres visibles, sin espacios al principio ni al final.");
        }

        public int Number(string option, int whenMissing, int max)
        {
            if (!_values.TryGetValue(option, out var text)) { return whenMissing; }
            return int.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture, out var number) && number >= 1 && number <= max ? number
                : throw new UsageException($"{option} debe ser un número entre 1 y {max}.");
        }

        private string Required(string option) => _values.TryGetValue(option, out var value) ? value : throw new UsageException($"Falta {option}.");
    }
}
