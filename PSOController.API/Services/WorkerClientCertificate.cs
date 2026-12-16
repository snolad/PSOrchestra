using System.Security.Cryptography.X509Certificates;
using PSOrchestra.Common.Security;

namespace PSOController.API.Services;

/// <summary>
/// Certificat client que l'API présente aux Workers (mTLS), désigné par son empreinte dans
/// <c>WorkerAuth:ClientCertificateThumbprint</c>. Cherché dans LocalMachine\My puis CurrentUser\My.
/// </summary>
/// <remarks>
/// Sous IIS, l'identité du pool de l'API doit pouvoir lire la clé privée
/// (certlm.msc → certificat → Toutes les tâches → Gérer les clés privées).
/// Un changement de certificat nécessite un redémarrage de l'API (modifier la config suffit sous IIS).
/// </remarks>
public sealed class WorkerClientCertificate
{
    public const string ConfigKey = "WorkerAuth:ClientCertificateThumbprint";

    /// <summary>null si aucun certificat n'est configuré (Workers locaux en HTTP).</summary>
    public X509Certificate2? Certificate { get; }

    public WorkerClientCertificate(IConfiguration config, WorkerRegistry registry, ILogger<WorkerClientCertificate> logger)
    {
        var thumbprint = ClientCertificateValidator.Normalize(config[ConfigKey]);

        if (thumbprint.Length == 0)
        {
            if (registry.All.Any(w => w.BaseUri.Scheme == Uri.UriSchemeHttps))
                logger.LogWarning("Aucun certificat client configuré ({Key}) : les Workers en HTTPS qui exigent " +
                    "un certificat refuseront les appels de l'API.", ConfigKey);
            return;
        }

        Certificate = ClientCertificateLoader.Load(thumbprint, ConfigKey);

        var daysLeft = (Certificate.NotAfter - DateTime.Now).TotalDays;
        if (daysLeft < 30)
            logger.LogWarning("Le certificat client des Workers {Subject} expire dans {Days:N0} jours ({NotAfter}).",
                Certificate.Subject, daysLeft, Certificate.NotAfter);
        else
            logger.LogInformation("Certificat client des Workers : {Subject} ({Thumbprint}), valide jusqu'au {NotAfter}.",
                Certificate.Subject, thumbprint, Certificate.NotAfter);
    }
}
