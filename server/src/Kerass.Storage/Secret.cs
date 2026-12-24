using System.Buffers;
using System.Buffers.Text;
using System.Security.Cryptography;
using System.Text;

namespace Kerass.Storage;

// Un secreto recién creado. Solo se obtiene con Reveal: escribirlo por descuido en un registro o un mensaje no lo muestra.
public sealed class Secret
{
    private const string CodePrefix = "kerass_enroll_";
    private const string CredentialPrefix = "kerass_agent_";
    private const int RandomLength = 43; // 32 bytes en Base64Url.

    private readonly string _text;

    private static readonly SearchValues<char> Base64UrlCharacters =
        SearchValues.Create("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_");

    private Secret(string prefix) => _text = prefix + Base64Url.EncodeToString(RandomNumberGenerator.GetBytes(32));

    // El prefijo permite reconocerlo si aparece donde no debe.
    public static Secret NewEnrollmentCode() => new(CodePrefix);

    public static Secret NewAgentCredential() => new(CredentialPrefix);

    public string Reveal() => _text;

    // Lo único que recibe la base de datos. Basta un hash rápido: 256 bits al azar no se pueden adivinar.
    public byte[] Hash() => HashOf(_text);

    // Incluye el prefijo: un código no puede pasar por otro tipo de secreto.
    public static byte[] HashOf(string text) => SHA256.HashData(Encoding.UTF8.GetBytes(text));

    // Hash de un secreto recibido, o null si no tiene la forma esperada: así no se molesta a la base.
    public static byte[]? HashOfCode(string text) => HashOf(text, CodePrefix);

    public static byte[]? HashOfCredential(string text) => HashOf(text, CredentialPrefix);

    private static byte[]? HashOf(string text, string prefix) =>
        text.Length == prefix.Length + RandomLength && text.StartsWith(prefix, StringComparison.Ordinal)
        && text.AsSpan(prefix.Length).IndexOfAnyExcept(Base64UrlCharacters) < 0 ? HashOf(text) : null;

    public override string ToString() => "[secreto]";
}
