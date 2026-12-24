using Kerass.Itsm;

namespace Kerass.Admin;

// "itsm check": entra en LEVIAIR, busca una referencia inexistente y comprueba la categoría. No crea nada y no usa la base de datos,
// así que funciona con el envío en pausa. Solo muestra textos propios: ni la dirección, ni la cuenta, ni lo que responda la plataforma.
public static class ItsmCheck
{
    public static async Task<int> RunAsync(Func<string, string?> read, TextWriter output, TextWriter error, CancellationToken cancellation)
    {
        LeviairPlatform platform;
        try
        {
            if (TicketSettings.Read(read).Account is not { } account)
            {
                await error.WriteLineAsync("La integración no está configurada: ejecuta la orden con deploy/compose.itsm.yaml.");
                return AdminCli.BadUsage;
            }
            platform = new(account);
        }
        catch (Exception exception) when (exception is InvalidOperationException or ArgumentException)
        {
            await error.WriteLineAsync(exception is InvalidOperationException ? exception.Message : "La dirección de la plataforma debe usar HTTPS.");
            return AdminCli.BadUsage;
        }

        using (platform)
        {
            var answer = await platform.CheckAsync(cancellation);
            if (answer.Outcome == TicketOutcome.Done)
            {
                await output.WriteLineAsync("Conexión, cuenta y categoría correctas. No se ha creado ningún ticket.");
                return AdminCli.Done;
            }
            await error.WriteLineAsync(answer.Code switch
            {
                "unreachable" => "No se puede conectar con el proxy, o su certificado no es válido.",
                "login_rejected" or "session_rejected" => "LEVIAIR no admite la cuenta. No lo repitas sin corregirla: al quinto fallo la bloquea 15 minutos.",
                "rate_limited" => "LEVIAIR pide esperar por demasiados intentos.",
                "category_missing" => "La cuenta funciona, pero la categoría no existe o está desactivada.",
                _ => $"LEVIAIR no ha respondido como se esperaba ({answer.Code}). Puede estar apagado o sin enlazar con el proxy.",
            });
            return answer.Outcome == TicketOutcome.Unavailable ? AdminCli.Unavailable : AdminCli.Rejected;
        }
    }
}
