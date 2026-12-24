using System.Globalization;
using System.Text.Json;

namespace Kerass.Core;

// Responde sobre un número mirando cómo está escrito. Convertirlo antes a un tipo de .NET podría
// redondearlo, y 1.00000000000000000000000000000000001 pasaría por entero.
internal static class JsonNumber
{
    public static bool IsNegative(JsonElement number)
    {
        var (digits, _) = Split(number);
        return number.GetRawText()[0] == '-' && digits.Length > 0;
    }

    // Para JSON Schema, 19045.0 y 1e3 son enteros: cuenta el valor, no la escritura.
    public static bool IsInteger(JsonElement number)
    {
        var (digits, power) = Split(number);
        return digits.Length == 0 || power >= 0;
    }

    // Separa el número en cifras significativas y potencia de diez: 12.50 es 125 y -1. El cero no tiene cifras.
    private static (string Digits, decimal Power) Split(JsonElement number)
    {
        var parts = number.GetRawText().TrimStart('-').Split('e', 'E');
        var mantissa = parts[0].Split('.');
        var fraction = mantissa.Length > 1 ? mantissa[1] : "";
        var all = mantissa[0] + fraction;
        var digits = all.TrimEnd('0');
        decimal exponent = 0;
        if (parts.Length > 1 && !decimal.TryParse(parts[1], NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out exponent))
        {
            // Exponente desmesurado: basta con conservar su signo.
            exponent = parts[1][0] == '-' ? -ReportLimits.MaxBytes * 2m : ReportLimits.MaxBytes * 2m;
        }
        return (digits.TrimStart('0'), exponent - fraction.Length + (all.Length - digits.Length));
    }
}
