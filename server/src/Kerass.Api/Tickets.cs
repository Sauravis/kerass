using Kerass.Itsm;
using Kerass.Storage;
using Npgsql;

// Las pruebas con la copia de LEVIAIR usan TicketSender. Aquí y no en el proyecto: así no hay que restaurar los paquetes otra vez.
[assembly: System.Runtime.CompilerServices.InternalsVisibleTo("Kerass.LeviairTests")]

namespace Kerass.Api;

// Envía los encargos de uno en uno. La base de datos recuerda en qué punto está cada uno: si el proceso se interrumpe, sigue otro.
internal sealed class TicketSender(TicketQueue queue, ITicketPlatform platform, TimeProvider clock, ILogger logger)
{
    // Devuelve false si no había nada que enviar.
    public async Task<bool> SendNextAsync(CancellationToken cancellation)
    {
        // El plazo empieza antes de reservar, para que nunca termine después que la reserva.
        using var limit = new CancellationTokenSource(TicketQueue.MaxAttemptTime, clock);
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(limit.Token, cancellation);
        if (await queue.ClaimAsync(clock.GetUtcNow(), stop.Token) is not { } ticket) { return false; }

        var answer = await DeliverAsync(ticket, stop.Token);
        // Lo que se sabe se guarda aunque el servicio se esté apagando.
        var saved = await SaveAsync(ticket, answer);
        logger.LogInformation("Ticket: resultado {Result}, intento {Attempt}", saved ? answer.Code : "lease_lost", ticket.Attempts);
        return true;
    }

    private async Task<TicketAnswer> DeliverAsync(ClaimedTicket ticket, CancellationToken cancellation)
    {
        if (ticket.MustSearch)
        {
            var found = await platform.FindAsync(ticket.Reference, cancellation);
            // Solo se crea si la plataforma asegura que no está.
            if (found.Outcome != TicketOutcome.Done || found.TicketIds.Count > 0) { return found; }
        }
        return await platform.CreateAsync(ticket.Title, ticket.Description, cancellation);
    }

    private Task<bool> SaveAsync(ClaimedTicket ticket, TicketAnswer answer)
    {
        var (now, always) = (clock.GetUtcNow(), CancellationToken.None);
        return answer.Outcome switch
        {
            TicketOutcome.Done => queue.SentAsync(ticket, answer.TicketIds[0], answer.TicketIds.Count > 1, now, always),
            TicketOutcome.Unavailable => queue.WaitAllAsync(ticket, answer.Code, answer.RetryAfter, now, always),
            TicketOutcome.Uncertain => queue.RetryLaterAsync(ticket, answer.Code, uncertain: true, now, always),
            TicketOutcome.Rejected => queue.FailedAsync(ticket, answer.Code, always),
            TicketOutcome.LoginRejected => queue.PauseAsync(ticket, answer.Code, now, always),
            _ => throw new InvalidOperationException("Resultado de la plataforma sin tratar."),
        };
    }
}

// Tarea de fondo de la propia API: no hace falta otro servicio (D-01).
internal sealed class TicketWorker(TicketSettings settings, IServiceProvider services, TimeProvider clock, ILoggerFactory loggers) : BackgroundService
{
    public static readonly TimeSpan Interval = TimeSpan.FromSeconds(10);

    private readonly ILogger logger = loggers.CreateLogger("Kerass.Api.Tickets");
    // Se crea al arrancar: una dirección no admitida impide que el servicio empiece.
    private readonly LeviairPlatform? platform = settings.Account is { } account ? new(account) : null;

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        if (platform is null) { return; }
        using var timer = new PeriodicTimer(Interval, clock);
        var paused = false;
        try
        {
            // Cada arranque empieza en pausa. Hasta que conste en la base, no se envía nada.
            do { if (paused) { await SendAllAsync(stoppingToken); } else { paused = await PauseAsync(stoppingToken); } } while (await timer.WaitForNextTickAsync(stoppingToken));
        }
        catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested) { }
    }

    private TicketQueue NewQueue() => new(services.GetRequiredService<NpgsqlDataSource>(), settings.OrganizationId!.Value, settings.MaxPerHour);

    private async Task<bool> PauseAsync(CancellationToken cancellation)
    {
        try
        {
            await NewQueue().PauseOnStartAsync(clock.GetUtcNow(), cancellation);
            logger.LogInformation("Ticket: envío en pausa hasta que lo reanude una persona");
            return true;
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { throw; }
        catch (Exception error) { logger.LogError("Ticket: resultado internal_error, causa {Type}", error.GetType().Name); return false; }
    }

    private async Task SendAllAsync(CancellationToken cancellation)
    {
        try
        {
            var sender = new TicketSender(NewQueue(), platform!, clock, logger);
            while (await sender.SendNextAsync(cancellation)) { }
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { throw; }
        // La tarea sigue viva y lo intentará en la próxima vuelta. El mensaje no se registra: podría citar datos.
        catch (Exception error) { logger.LogError("Ticket: resultado internal_error, causa {Type}", error.GetType().Name); }
    }

    public override void Dispose()
    {
        platform?.Dispose();
        base.Dispose();
    }
}
