using System.Security.Cryptography.X509Certificates;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Configuration;

namespace PSOrchestra.Common.Security;

/// <summary>Résultat de la vérification d'un certificat client.</summary>
public enum ClientCertificateCheck
{
    /// <summary>Empreinte autorisée et certificat dans sa période de validité.</summary>
    Accepted,
    /// <summary>Aucun certificat présenté (→ 401).</summary>
    Missing,
    /// <summary>Empreinte inconnue ou certificat hors validité (→ 403).</summary>
    Rejected,
}

/// <summary>
/// Vérifie un certificat client par rapport à une liste d'empreintes autorisées
/// (section ClientCertificate:Thumbprints). Utilisé par l'API (clients finaux) et par les Workers (l'API).
/// </summary>
/// <remarks>
/// La chaîne de certification n'est pas vérifiée : c'est la liste d'empreintes qui fait foi,
/// ce qui permet d'utiliser des certificats autosignés ou émis par l'AC d'un autre domaine AD.
/// </remarks>
public sealed class ClientCertificateValidator
{
    public const string ConfigSection = "ClientCertificate:Thumbprints";

    private readonly HashSet<string> _thumbprints;

    public ClientCertificateValidator(IEnumerable<string> thumbprints) =>
        _thumbprints = thumbprints.Select(Normalize).Where(t => t.Length > 0).ToHashSet(StringComparer.Ordinal);

    public static ClientCertificateValidator FromConfiguration(IConfiguration config) =>
        new(config.GetSection(ConfigSection).Get<string[]>() ?? []);

    /// <summary>Aucune empreinte configurée.</summary>
    public bool IsEmpty => _thumbprints.Count == 0;

    public ClientCertificateCheck Check(X509Certificate2? cert)
    {
        if (cert is null) return ClientCertificateCheck.Missing;
        return _thumbprints.Contains(Normalize(cert.Thumbprint)) && IsInValidityPeriod(cert)
            ? ClientCertificateCheck.Accepted
            : ClientCertificateCheck.Rejected;
    }

    /// <summary>
    /// Certificat client de la requête. Sous IIS ou avec une renégociation TLS,
    /// il peut n'être demandé qu'à ce moment-là.
    /// </summary>
    public static async Task<X509Certificate2?> GetClientCertificateAsync(HttpContext http) =>
        http.Connection.ClientCertificate
        ?? await http.Connection.GetClientCertificateAsync(http.RequestAborted);

    public static bool IsInValidityPeriod(X509Certificate2 cert)
    {
        var now = DateTime.Now; // NotBefore / NotAfter sont en heure locale
        return now >= cert.NotBefore && now <= cert.NotAfter;
    }

    /// <summary>
    /// Ne garde que les caractères hexadécimaux en majuscules : tolère espaces, ":" et le caractère
    /// invisible U+200E qu'ajoute la copie depuis la console des certificats Windows.
    /// </summary>
    public static string Normalize(string? thumbprint) =>
        new((thumbprint ?? "").Where(Uri.IsHexDigit).Select(char.ToUpperInvariant).ToArray());
}
