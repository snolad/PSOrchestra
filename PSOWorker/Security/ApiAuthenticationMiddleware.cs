using System.Net;
using PSOrchestra.Common.Security;

namespace PSOWorker.Security;

/// <summary>
/// Contrôle d'accès du Worker, appliqué à toutes les routes sauf /hangfire (local uniquement par Hangfire).
/// <list type="bullet">
/// <item><b>ClientCertificate:Thumbprints renseigné</b> (Worker distant) : seul un certificat client dont
/// l'empreinte est listée (celui de l'API) est accepté. 401 sans certificat, 403 sinon. Y compris en local.</item>
/// <item><b>Liste vide</b> (Worker sur le même serveur que l'API, en HTTP) : seuls les appels
/// depuis la machine elle-même sont acceptés, 403 pour les autres.</item>
/// </list>
/// </summary>
public class ApiAuthenticationMiddleware(RequestDelegate next, ClientCertificateValidator validator,
    ILogger<ApiAuthenticationMiddleware> logger)
{
    public async Task InvokeAsync(HttpContext http)
    {
        if (validator.IsEmpty)
        {
            if (http.Connection.RemoteIpAddress is { } ip && IPAddress.IsLoopback(ip))
            {
                await next(http);
                return;
            }

            logger.LogWarning("Requête {Path} depuis {Ip} refusée : appels distants interdits sans " +
                "ClientCertificate:Thumbprints.", http.Request.Path, http.Connection.RemoteIpAddress);
            http.Response.StatusCode = StatusCodes.Status403Forbidden;
            return;
        }

        var cert = await ClientCertificateValidator.GetClientCertificateAsync(http);
        switch (validator.Check(cert))
        {
            case ClientCertificateCheck.Accepted:
                await next(http);
                return;

            case ClientCertificateCheck.Missing:
                logger.LogWarning("Requête {Path} depuis {Ip} refusée : aucun certificat client.",
                    http.Request.Path, http.Connection.RemoteIpAddress);
                http.Response.StatusCode = StatusCodes.Status401Unauthorized;
                return;

            default:
                logger.LogWarning("Requête {Path} depuis {Ip} refusée : certificat {Subject} ({Thumbprint}) non autorisé ou hors validité.",
                    http.Request.Path, http.Connection.RemoteIpAddress, cert!.Subject,
                    ClientCertificateValidator.Normalize(cert.Thumbprint));
                http.Response.StatusCode = StatusCodes.Status403Forbidden;
                return;
        }
    }
}
