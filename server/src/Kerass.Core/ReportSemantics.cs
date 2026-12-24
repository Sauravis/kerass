using System.Globalization;
using System.Text.Json;

namespace Kerass.Core;

// Comprueba lo que el esquema no puede expresar. Solo recibe informes que ya lo cumplen.
internal static class ReportSemantics
{
    public static List<ReportError> Check(JsonElement report, int maxErrors, Deadline deadline)
    {
        var errors = new List<ReportError>();
        // El esquema acepta un 30 de febrero, porque solo mira la forma del texto.
        // Que la fecha sea futura o antigua no es un error aquí: el reloj del equipo puede estar mal.
        if (!IsRealDate(report.GetProperty("collected_at").GetString()!))
        {
            errors.Add(new ReportError(ErrorKind.Semantic, "date_not_real", "/collected_at"));
        }
        CheckNumbers(report, "", errors, maxErrors, deadline);
        return errors;
    }

    private static bool IsRealDate(string text) => DateTime.TryParseExact(
        text, "yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture, DateTimeStyles.None, out _);

    // JSON no limita el tamaño de un número. El agente convierte los suyos a Int64 o a un decimal menor,
    // así que uno mayor no puede venir de él y no cabría en los tipos de .NET.
    private static void CheckNumbers(JsonElement element, string path, List<ReportError> errors, int maxErrors, Deadline deadline)
    {
        deadline.Check();
        if (errors.Count >= maxErrors) { return; }
        switch (element.ValueKind)
        {
            case JsonValueKind.Object:
                foreach (var property in element.EnumerateObject()) { CheckNumbers(property.Value, $"{path}/{property.Name}", errors, maxErrors, deadline); }
                break;
            case JsonValueKind.Array:
                var index = 0;
                foreach (var item in element.EnumerateArray()) { CheckNumbers(item, $"{path}/{index++}", errors, maxErrors, deadline); }
                break;
            case JsonValueKind.Number when !element.TryGetDecimal(out var number) || number > long.MaxValue:
                errors.Add(new ReportError(ErrorKind.Semantic, "number_out_of_range", path));
                break;
        }
    }
}
