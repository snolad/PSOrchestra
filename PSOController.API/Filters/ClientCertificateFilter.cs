using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Filters;
using PSOrchestra.Common.Security;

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
public class ClientCertificateFilter(ClientCertificateValidator validator, ILogger<ClientCertificateFilter> logger)
    : IAsyncAuthorizationFilter
{
    /// <summary>Appelé au démarrage : sans empreinte configurée, l'API refuse de démarrer plutôt que de répondre 500.</summary>
    public static void ValidateAtStartup(ClientCertificateValidator validator)
    {
        if (validator.IsEmpty)
            throw new InvalidOperationException(
                $"La configuration '{ClientCertificateValidator.ConfigSection}' est vide ou manquante.");
    }

    public async Task OnAuthorizationAsync(AuthorizationFilterContext context)
    {
        var http = context.HttpContext;
        var cert = await ClientCertificateValidator.GetClientCertificateAsync(http);

        switch (validator.Check(cert))
        {
            case ClientCertificateCheck.Missing:
                logger.LogWarning("Requête {Path} refusée : aucun certificat client.", http.Request.Path);
                context.Result = new UnauthorizedResult();
                break;

            case ClientCertificateCheck.Rejected:
                logger.LogWarning("Requête {Path} refusée : certificat {Subject} ({Thumbprint}) non autorisé ou hors validité.",
                    http.Request.Path, cert!.Subject, ClientCertificateValidator.Normalize(cert.Thumbprint));
                // Pas ForbidResult : il exige un schéma d'authentification enregistré
                context.Result = new StatusCodeResult(StatusCodes.Status403Forbidden);
                break;

            default:
                logger.LogDebug("Certificat {Subject} accepté.", cert!.Subject);
                break;
        }
    }
}
