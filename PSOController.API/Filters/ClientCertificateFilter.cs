using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Filters;

namespace PSOController.API.Filters;

/// <summary>
/// N'autorise que les requêtes présentant un certificat client dont l'empreinte figure
/// dans ClientCertificate:Thumbprints. 401 sans certificat, 403 si l'empreinte est inconnue ou le certificat expiré.
/// </summary>
/// <remarks>
/// Le certificat est lu dans HttpContext.Connection.ClientCertificate, alimenté par Kestrel (HTTPS)
/// ou par IIS, en in-process comme en out-of-process (en-tête MS-ASPNETCORE-CLIENTCERT vérifié
/// par l'intégration IIS d'ASP.NET Core).
/// </remarks>
public class ClientCertificateFilter : IAsyncAuthorizationFilter
{
    public const string ConfigSection = "ClientCertificate:Thumbprints";

    private readonly HashSet<string> _thumbprints;
    private readonly ILogger<ClientCertificateFilter> _logger;

    public ClientCertificateFilter(IConfiguration config, ILogger<ClientCertificateFilter> logger)
    {
        _logger = logger;
        _thumbprints = ReadThumbprints(config);
    }

    /// <summary>Empreintes autorisées, normalisées.</summary>
    public static HashSet<string> ReadThumbprints(IConfiguration config) =>
        (config.GetSection(ConfigSection).Get<string[]>() ?? [])
            .Select(Normalize)
            .Where(t => t.Length > 0)
            .ToHashSet(StringComparer.Ordinal);

    /// <summary>Appelé au démarrage : sans empreinte configurée, l'API refuse de démarrer plutôt que de répondre 500.</summary>
    public static void ValidateAtStartup(IConfiguration config)
    {
        if (ReadThumbprints(config).Count == 0)
            throw new InvalidOperationException($"La configuration '{ConfigSection}' est vide ou manquante.");
    }

    public async Task OnAuthorizationAsync(AuthorizationFilterContext context)
    {
        var http = context.HttpContext;
        // Sous IIS ou avec une renégociation TLS, le certificat peut n'être demandé qu'à ce moment-là
        var cert = http.Connection.ClientCertificate
            ?? await http.Connection.GetClientCertificateAsync(http.RequestAborted);

        if (cert is null)
        {
            _logger.LogWarning("Requête {Path} refusée : aucun certificat client.", http.Request.Path);
            context.Result = new UnauthorizedResult();
            return;
        }

        var thumbprint = Normalize(cert.Thumbprint);
        var now = DateTime.Now;
        if (!_thumbprints.Contains(thumbprint) || now < cert.NotBefore || now > cert.NotAfter)
        {
            _logger.LogWarning("Requête {Path} refusée : certificat {Subject} ({Thumbprint}) non autorisé ou hors validité.",
                http.Request.Path, cert.Subject, thumbprint);
            // Pas ForbidResult : il exige un schéma d'authentification enregistré
            context.Result = new StatusCodeResult(StatusCodes.Status403Forbidden);
            return;
        }

        _logger.LogDebug("Certificat {Subject} ({Thumbprint}) accepté.", cert.Subject, thumbprint);
    }

    /// <summary>
    /// Ne garde que les caractères hexadécimaux en majuscules : tolère espaces, ":" et le caractère
    /// invisible U+200E qu'ajoute la copie depuis la console des certificats Windows.
    /// </summary>
    private static string Normalize(string? thumbprint) =>
        new((thumbprint ?? "").Where(Uri.IsHexDigit).Select(char.ToUpperInvariant).ToArray());
}
