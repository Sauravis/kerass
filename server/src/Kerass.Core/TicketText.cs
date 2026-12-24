using System.Globalization;
using System.Text.RegularExpressions;

namespace Kerass.Core;

// Todo lo que sale de KERASS hacia la plataforma de tickets. Los textos son fijos y del informe solo se usa el objeto,
// cuando es un disco o un servicio: ni medidas, ni identificadores, ni nombres DNS.
public sealed partial record TicketText(string Reference, string Title, string Description)
{
    private const int MaxTitle = 200;

    // El alias lo escribe un administrador y describe el puesto.
    public static TicketText For(string reference, Problem problem, string alias, DateTimeOffset seenAt)
    {
        var what = Describe(problem);
        return new(reference, Shorten($"[{reference}] Crítico: {what} en {alias}"),
            $"""
            KERASS ha detectado un problema en un equipo.

            Problema: {what}
            Gravedad: crítica
            Equipo: {alias}
            Detectado: {seenAt.UtcDateTime.ToString("dd/MM/yyyy HH:mm", CultureInfo.InvariantCulture)} UTC
            Referencia: {reference}

            Ticket creado automáticamente. KERASS no lo actualiza ni lo cierra.
            """.ReplaceLineEndings("\n"));
    }

    // El alias completo está en la descripción. No se parte un carácter que ocupe dos posiciones.
    private static string Shorten(string title) => title.Length <= MaxTitle ? title
        : title[..(char.IsHighSurrogate(title[MaxTitle - 2]) ? MaxTitle - 2 : MaxTitle - 1)] + "…";

    private static string Describe(Problem problem) => problem.Rule switch
    {
        "disk.low_space" => Drive().IsMatch(problem.Target) ? $"queda muy poco espacio en {problem.Target}" : "queda muy poco espacio en un disco",
        "disk.unhealthy" => "Windows avisa de un fallo en un disco físico",
        "memory.low_available" => "queda muy poca memoria disponible",
        "service.stopped" => $"está detenido el servicio {problem.Target}",
        "network.disconnected" => "sin conexión de red",
        "network.no_internet" => "sin acceso a Internet",
        "network.gateway_unreachable" => "no responde la puerta de enlace",
        "dns.internal_failed" => "no se resuelven los nombres internos",
        "dns.external_failed" => "no se resuelven los nombres de Internet",
        "dns.resolution_failed" => "no funciona la resolución de nombres",
        "dns.name_failed" => "no se resuelve un nombre configurado",
        _ => "problema detectado por una regla de diagnóstico",
    };

    [GeneratedRegex(@"\A[A-Z]:\z", RegexOptions.CultureInvariant)]
    private static partial Regex Drive();
}
