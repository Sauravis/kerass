using System.Net;
using System.Net.Http.Json;
using System.Text.Json;

namespace Kerass.Itsm;

public sealed record LeviairAccount(Uri Address, string Email, string Password, int CategoryId)
{
    // Un registro escribiría también la contraseña.
    public override string ToString() => "[cuenta de LEVIAIR]";
}

// Traduce a la API de LEVIAIR: inicio de sesión con cookie y token CSRF. Escrito a partir de su código fuente;
// probado con el simulador y con una copia de su código (D-46, D-47). Atiende una petición cada vez.
public sealed class LeviairPlatform : ITicketPlatform, IDisposable
{
    private static readonly TimeSpan RequestTimeout = TimeSpan.FromSeconds(15);

    private readonly LeviairAccount account;
    private readonly HttpClient client;
    private string? csrfToken;

    public LeviairPlatform(LeviairAccount account) : this(account, RequestTimeout) { }

    // Para las pruebas: permite un plazo más corto.
    internal LeviairPlatform(LeviairAccount account, TimeSpan timeout)
    {
        // Sin cifrar solo se admite dentro de este equipo: viajan una contraseña y una sesión.
        if (account.Address.Scheme != Uri.UriSchemeHttps && !(account.Address.Scheme == Uri.UriSchemeHttp && account.Address.IsLoopback))
        {
            throw new ArgumentException("La dirección debe usar HTTPS, salvo en este mismo equipo.", nameof(account));
        }
        this.account = account;
        client = new HttpClient(new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            UseProxy = false,
            ConnectTimeout = TimeSpan.FromSeconds(5),
            // Una conexión nueva cada vez: .NET no puede repetir por su cuenta una petición enviada por una conexión antigua.
            PooledConnectionLifetime = TimeSpan.Zero,
        })
        {
            BaseAddress = account.Address,
            Timeout = timeout,
            MaxResponseContentBufferSize = 1024 * 1024,
        };
    }

    public async Task<TicketAnswer> FindAsync(string reference, CancellationToken cancellation)
    {
        var (failure, body) = await SendAsync(HttpMethod.Get, $"api/v1/tickets?perPage=100&search={Uri.EscapeDataString($"[{reference}]")}", null, cancellation);
        if (failure is not null) { return failure; }
        try
        {
            using var answer = JsonDocument.Parse(body);
            // LEVIAIR busca parte del título. Se comprueba otra vez, por si buscara de otra forma.
            return TicketAnswer.Done([.. answer.RootElement.GetProperty("data").EnumerateArray()
                .Where(ticket => ticket.GetProperty("title").GetString()!.Contains($"[{reference}]", StringComparison.Ordinal))
                .Select(ticket => ticket.GetProperty("id").GetInt64()).Order().Select(id => id.ToString(System.Globalization.CultureInfo.InvariantCulture))]);
        }
        // Sin entenderla, no se puede decir que no exista.
        catch (Exception error) when (IsUnreadable(error)) { return TicketAnswer.Fail(TicketOutcome.Unavailable, "unreadable_answer"); }
    }

    public async Task<TicketAnswer> CreateAsync(string title, string description, CancellationToken cancellation)
    {
        var (failure, body) = await SendAsync(HttpMethod.Post, "api/v1/tickets",
            new { type = "incident", title, description, categoryId = account.CategoryId }, cancellation);
        if (failure is not null) { return failure; }
        try
        {
            using var answer = JsonDocument.Parse(body);
            return TicketAnswer.Done(answer.RootElement.GetProperty("data").GetProperty("id").GetInt64().ToString(System.Globalization.CultureInfo.InvariantCulture));
        }
        // Dice que lo ha creado, pero no cuál es: hay que buscarlo.
        catch (Exception error) when (IsUnreadable(error)) { return TicketAnswer.Fail(TicketOutcome.Uncertain, "unreadable_answer"); }
    }

    public async Task<TicketAnswer> CheckAsync(CancellationToken cancellation)
    {
        var found = await FindAsync("KERASS-000000000000", cancellation);
        if (found.Outcome != TicketOutcome.Done) { return found; }
        var (failure, body) = await SendAsync(HttpMethod.Get, "api/v1/tickets/catalog", null, cancellation);
        if (failure is not null) { return failure; }
        try
        {
            using var answer = JsonDocument.Parse(body);
            return answer.RootElement.GetProperty("data").GetProperty("categories").EnumerateArray().Any(category => category.GetProperty("id").GetInt64() == account.CategoryId)
                ? TicketAnswer.Done() : TicketAnswer.Fail(TicketOutcome.Rejected, "category_missing");
        }
        catch (Exception error) when (IsUnreadable(error)) { return TicketAnswer.Fail(TicketOutcome.Unavailable, "unreadable_answer"); }
    }

    public void Dispose() => client.Dispose();

    // Envía con la sesión abierta. Si ha caducado, la abre otra vez y repite; si el token CSRF no vale, lo pide de nuevo y repite.
    // En ambos casos LEVIAIR ha rechazado la petición antes de hacer nada. Cada arreglo se intenta una sola vez.
    private async Task<(TicketAnswer? Failure, byte[] Body)> SendAsync(HttpMethod method, string path, object? content, CancellationToken cancellation)
    {
        var (loggedIn, refreshed) = (false, false);
        while (true)
        {
            if (csrfToken is null)
            {
                if (loggedIn) { return (TicketAnswer.Fail(TicketOutcome.LoginRejected, "session_rejected"), []); }
                loggedIn = true;
                if (await LoginAsync(cancellation) is { } rejected) { return (rejected, []); }
            }

            var answer = await ExchangeAsync(method, path, content, cancellation);
            if (answer.Failure is not null) { return (answer.Failure, []); }
            var status = (int)answer.Status;
            if (status is >= 200 and < 300) { return (null, answer.Body); }
            if (status == 401) { csrfToken = null; continue; }
            if (status == 403 && !refreshed && ErrorCode(answer.Body) == "csrf_token_invalid")
            {
                refreshed = true;
                if (await RefreshAsync(cancellation) is { } failed) { return (failed, []); }
                continue;
            }
            return (Describe(method, answer), []);
        }
    }

    private async Task<TicketAnswer?> LoginAsync(CancellationToken cancellation)
    {
        var answer = await ExchangeAsync(HttpMethod.Post, "api/v1/auth/login", new { email = account.Email, password = account.Password }, cancellation);
        // Aquí todavía no se ha pedido ningún ticket: no hay nada dudoso.
        if (answer.Failure is not null) { return answer.Failure with { Outcome = TicketOutcome.Unavailable }; }
        var status = (int)answer.Status;
        if (status is >= 200 and < 300 && (csrfToken = Token(answer.Body)) is not null) { return null; }
        return status is 429 or >= 500 ? Describe(HttpMethod.Get, answer) : TicketAnswer.Fail(TicketOutcome.LoginRejected, "login_rejected");
    }

    private async Task<TicketAnswer?> RefreshAsync(CancellationToken cancellation)
    {
        var answer = await ExchangeAsync(HttpMethod.Get, "api/v1/auth/me", null, cancellation);
        if (answer.Failure is not null) { return answer.Failure; }
        // Si tampoco vale la sesión, el token queda vacío y se abrirá otra.
        csrfToken = (int)answer.Status is >= 200 and < 300 ? Token(answer.Body) : null;
        return (int)answer.Status is 429 or >= 500 ? Describe(HttpMethod.Get, answer) : null;
    }

    private sealed record Exchange(TicketAnswer? Failure, HttpStatusCode Status, byte[] Body, TimeSpan? RetryAfter);

    private async Task<Exchange> ExchangeAsync(HttpMethod method, string path, object? content, CancellationToken cancellation)
    {
        using var request = new HttpRequestMessage(method, path) { Content = content is null ? null : JsonContent.Create(content) };
        if (csrfToken is not null) { request.Headers.Add("X-CSRF-Token", csrfToken); }
        try
        {
            using var response = await client.SendAsync(request, cancellation);
            return new(null, response.StatusCode, await response.Content.ReadAsByteArrayAsync(cancellation), response.Headers.RetryAfter?.Delta);
        }
        // No se llegó a conectar: la petición no salió.
        catch (HttpRequestException error) when (error.HttpRequestError is HttpRequestError.ConnectionError or HttpRequestError.NameResolutionError or HttpRequestError.SecureConnectionError)
        {
            return new(TicketAnswer.Fail(TicketOutcome.Unavailable, "unreachable"), default, [], null);
        }
        // Un corte, una respuesta que no llega o un plazo agotado. Al consultar no importa; al crear, queda la duda.
        catch (Exception error) when (error is HttpRequestException or OperationCanceledException or IOException)
        {
            return new(TicketAnswer.Fail(method == HttpMethod.Post ? TicketOutcome.Uncertain : TicketOutcome.Unavailable, "no_answer"), default, [], null);
        }
    }

    private static TicketAnswer Describe(HttpMethod method, Exchange answer) => (int)answer.Status switch
    {
        429 => TicketAnswer.Fail(TicketOutcome.Unavailable, "rate_limited", answer.RetryAfter),
        // Pudo fallar después de guardarlo.
        >= 500 => TicketAnswer.Fail(method == HttpMethod.Post ? TicketOutcome.Uncertain : TicketOutcome.Unavailable, "service_error", method == HttpMethod.Post ? null : answer.RetryAfter),
        403 => TicketAnswer.Fail(TicketOutcome.Rejected, "forbidden"),
        422 => TicketAnswer.Fail(TicketOutcome.Rejected, "invalid_ticket"),
        _ => TicketAnswer.Fail(TicketOutcome.Rejected, "unexpected_answer"),
    };

    private static string? Token(byte[] body) => Text(body, "data", "csrfToken");
    private static string? ErrorCode(byte[] body) => Text(body, "error", "code");

    private static string? Text(byte[] body, string parent, string name)
    {
        try
        {
            using var answer = JsonDocument.Parse(body);
            return answer.RootElement.GetProperty(parent).GetProperty(name).GetString();
        }
        catch (Exception error) when (IsUnreadable(error)) { return null; }
    }

    private static bool IsUnreadable(Exception error) => error is JsonException or InvalidOperationException or KeyNotFoundException or FormatException or NullReferenceException;
}
