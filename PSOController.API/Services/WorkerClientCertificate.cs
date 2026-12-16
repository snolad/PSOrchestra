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

    private const string ClientAuthOid = "1.3.6.1.5.5.7.3.2";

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

        Certificate = Find(StoreLocation.LocalMachine, thumbprint) ?? Find(StoreLocation.CurrentUser, thumbprint)
            ?? throw new InvalidOperationException(
                $"Certificat {thumbprint} ({ConfigKey}) introuvable dans LocalMachine\\My ou CurrentUser\\My.");

        if (!Certificate.HasPrivateKey)
            throw new InvalidOperationException(
                $"Certificat {thumbprint} ({ConfigKey}) : pas de clé privée, ou clé privée non lisible par le compte " +
                $"{Environment.UserDomainName}\\{Environment.UserName}.");

        // .NET ne présente pas un certificat dont l'EKU exclut l'authentification client :
        // le Worker répondrait 401 sans autre indice.
        var eku = Certificate.Extensions.OfType<X509EnhancedKeyUsageExtension>().FirstOrDefault();
        if (eku is not null && !eku.EnhancedKeyUsages.Cast<System.Security.Cryptography.Oid>().Any(o => o.Value == ClientAuthOid))
            throw new InvalidOperationException(
                $"Certificat {thumbprint} ({ConfigKey}) : l'usage « Authentification du client » ({ClientAuthOid}) est absent.");

        if (!ClientCertificateValidator.IsInValidityPeriod(Certificate))
            throw new InvalidOperationException(
                $"Certificat {thumbprint} ({ConfigKey}) hors validité (du {Certificate.NotBefore} au {Certificate.NotAfter}).");

        var daysLeft = (Certificate.NotAfter - DateTime.Now).TotalDays;
        if (daysLeft < 30)
            logger.LogWarning("Le certificat client des Workers {Subject} expire dans {Days:N0} jours ({NotAfter}).",
                Certificate.Subject, daysLeft, Certificate.NotAfter);
        else
            logger.LogInformation("Certificat client des Workers : {Subject} ({Thumbprint}), valide jusqu'au {NotAfter}.",
                Certificate.Subject, thumbprint, Certificate.NotAfter);
    }

    private static X509Certificate2? Find(StoreLocation location, string thumbprint)
    {
        try
        {
            using var store = new X509Store(StoreName.My, location);
            store.Open(OpenFlags.ReadOnly | OpenFlags.OpenExistingOnly);
            // validOnly: false : les dates sont vérifiées ci-dessus, la chaîne n'a pas à être approuvée localement
            return store.Certificates.Find(X509FindType.FindByThumbprint, thumbprint, validOnly: false)
                .OfType<X509Certificate2>().FirstOrDefault();
        }
        catch (System.Security.Cryptography.CryptographicException)
        {
            // Magasin inaccessible (ex. CurrentUser d'un pool IIS sans profil chargé)
            return null;
        }
    }
}
