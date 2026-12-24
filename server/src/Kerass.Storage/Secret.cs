using System.Buffers.Text;
using System.Security.Cryptography;
using System.Text;

namespace Kerass.Storage;

// Un secreto recién creado. Solo se obtiene con Reveal: escribirlo por descuido en un registro o un mensaje no lo muestra.
public sealed class Secret
{
    private readonly string _text;

    private Secret(string prefix) => _text = prefix + Base64Url.EncodeToString(RandomNumberGenerator.GetBytes(32));

    // El prefijo permite reconocerlo si aparece donde no debe.
    public static Secret NewEnrollmentCode() => new("kerass_enroll_");

    public string Reveal() => _text;

    // Lo único que recibe la base de datos. Basta un hash rápido: 256 bits al azar no se pueden adivinar.
    public byte[] Hash() => HashOf(_text);

    // Incluye el prefijo: un código no puede pasar por otro tipo de secreto.
    public static byte[] HashOf(string text) => SHA256.HashData(Encoding.UTF8.GetBytes(text));

    public override string ToString() => "[secreto]";
}
