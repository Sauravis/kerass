using System.Globalization;

namespace Kerass.Itsm;

// La plataforma de tickets, si hay alguna. Sin configuración, KERASS sigue las incidencias y no crea encargos (D-46).
public sealed record TicketSettings(Guid? OrganizationId, LeviairAccount? Account, int MaxPerHour)
{
    public const int DefaultPerHour = 2;
    public const int HighestPerHour = 20;

    private static readonly string[] Keys = ["OrganizationId", "BaseAddress", "Email", "Password", "CategoryId"];

    // Los errores nombran el dato que falla, nunca su valor.
    public static TicketSettings Read(Func<string, string?> read)
    {
        var values = Keys.ToDictionary(key => key, read);
        if (values.Values.All(string.IsNullOrEmpty)) { return new(null, null, DefaultPerHour); }
        if (values.FirstOrDefault(value => string.IsNullOrEmpty(value.Value)).Key is { } missing) { throw Invalid(missing); }

        if (!Guid.TryParse(values["OrganizationId"], out var organization)) { throw Invalid("OrganizationId"); }
        if (!Uri.TryCreate(values["BaseAddress"], UriKind.Absolute, out var address)) { throw Invalid("BaseAddress"); }
        if (!int.TryParse(values["CategoryId"], NumberStyles.None, CultureInfo.InvariantCulture, out var category) || category == 0) { throw Invalid("CategoryId"); }
        var limit = DefaultPerHour;
        if (read("MaxPerHour") is { Length: > 0 } text && (!int.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture, out limit) || limit is < 1 or > HighestPerHour)) { throw Invalid("MaxPerHour"); }
        return new(organization, new(address, values["Email"]!, values["Password"]!, category), limit);
    }

    private static InvalidOperationException Invalid(string key) => new($"Falta Itsm:{key} o no es correcto.");
}
