using Microsoft.AspNetCore.Server.Kestrel.Core.Features;

namespace Kerass.Api;

// Resultado de recibir el cuerpo. Si hay error o el cliente se ha ido, Bytes contiene solo lo que llegó.
internal sealed record RequestBody(ReadOnlyMemory<byte> Bytes, HttpError? Error = null, bool ClientClosed = false)
{
    // Nunca guarda más de un byte por encima del máximo, declare o no su tamaño quien envía.
    public static async Task<RequestBody> ReadAsync(HttpContext context, int maxBytes, HttpError tooLarge, TimeSpan maxTime)
    {
        var request = context.Request;
        if (request.ContentLength > maxBytes) { return new(default, tooLarge); }

        // Kestrel exige por defecto una velocidad mínima. Se sustituye por una sola regla: un plazo total.
        if (context.Features.Get<IHttpMinRequestBodyDataRateFeature>() is { } rate) { rate.MinDataRate = null; }

        using var timeout = new CancellationTokenSource(maxTime);
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(timeout.Token, context.RequestAborted);
        var buffer = new byte[(int)(request.ContentLength ?? Math.Min(maxBytes, 16 * 1024)) + 1];
        var size = 0;
        try
        {
            while (true)
            {
                var read = await request.Body.ReadAsync(buffer.AsMemory(size), stop.Token);
                if (read == 0) { return new(buffer.AsMemory(0, size)); }
                size += read;
                if (size > maxBytes) { return Result(tooLarge); }
                if (size == buffer.Length) { Array.Resize(ref buffer, Math.Min(buffer.Length * 2, maxBytes + 1)); }
            }
        }
        // El orden importa: si el cliente se ha ido, da igual que también haya vencido el plazo.
        catch (Exception) when (context.RequestAborted.IsCancellationRequested) { return Closed(); }
        catch (OperationCanceledException) when (timeout.IsCancellationRequested) { return Result(HttpError.BodyTimeout); }
        // Kestrel avisa así de un cuerpo que supera su límite o que está mal formado o incompleto.
        catch (BadHttpRequestException error)
        {
            return Result(error.StatusCode == StatusCodes.Status413PayloadTooLarge ? tooLarge : HttpError.BodyIncomplete);
        }
        catch (IOException) { return Closed(); }

        RequestBody Result(HttpError error) => new(buffer.AsMemory(0, size), error);
        RequestBody Closed() => new(buffer.AsMemory(0, size), ClientClosed: true);
    }
}
