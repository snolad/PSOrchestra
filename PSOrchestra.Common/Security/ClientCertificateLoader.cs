using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace PSOrchestra.Common.Security;

/// <summary>
/// Charge depuis le magasin Windows un certificat que l'application présente comme certificat client
/// (mTLS vers les Workers, authentification Vault…). Cherché dans LocalMachine\My puis CurrentUser\My.
/// </summary>
/// <remarks>
/// Sous IIS, l'identité du pool doit pouvoir lire la clé privée
/// (certlm.msc → certificat → Toutes les tâches → Gérer les clés privées).
/// </remarks>
public static class ClientCertificateLoader
{
    private const string ClientAuthOid = "1.3.6.1.5.5.7.3.2";

    /// <summary>
    /// Renvoie le certificat d'empreinte <paramref name="thumbprint"/>, ou lève une
    /// <see cref="InvalidOperationException"/> explicite s'il est introuvable ou inutilisable.
    /// </summary>
    /// <param name="configKey">Clé de configuration d'origine, citée dans les messages d'erreur.</param>
    public static X509Certificate2 Load(string? thumbprint, string configKey)
    {
        var tp = ClientCertificateValidator.Normalize(thumbprint);
        if (tp.Length == 0)
            throw new InvalidOperationException($"Aucune empreinte de certificat configurée ({configKey}).");

        var cert = Find(StoreLocation.LocalMachine, tp) ?? Find(StoreLocation.CurrentUser, tp)
            ?? throw new InvalidOperationException(
                $"Certificat {tp} ({configKey}) introuvable dans LocalMachine\\My ou CurrentUser\\My.");

        if (!cert.HasPrivateKey)
            throw new InvalidOperationException(
                $"Certificat {tp} ({configKey}) : pas de clé privée, ou clé privée non lisible par le compte " +
                $"{Environment.UserDomainName}\\{Environment.UserName}.");

        // HasPrivateKey ne dit pas si le compte courant a le droit de lire la clé. Sans ce droit,
        // .NET ne présente aucun certificat pendant la négociation TLS, sans la moindre erreur :
        // le serveur voit simplement « aucun certificat client ». On essaie donc de signer.
        if (!CanSignWithPrivateKey(cert, out var keyError))
            throw new InvalidOperationException(
                $"Certificat {tp} ({configKey}) : clé privée inutilisable par le compte " +
                $"{Environment.UserDomainName}\\{Environment.UserName} ({keyError}). Donner la lecture de la clé privée " +
                "à ce compte : certlm.msc → certificat → Toutes les tâches → Gérer les clés privées.");

        // .NET ne présente pas un certificat dont l'EKU exclut l'authentification client :
        // le serveur répondrait 401/403 sans autre indice.
        var eku = cert.Extensions.OfType<X509EnhancedKeyUsageExtension>().FirstOrDefault();
        if (eku is not null && !eku.EnhancedKeyUsages.Cast<Oid>().Any(o => o.Value == ClientAuthOid))
            throw new InvalidOperationException(
                $"Certificat {tp} ({configKey}) : l'usage « Authentification du client » ({ClientAuthOid}) est absent.");

        if (!ClientCertificateValidator.IsInValidityPeriod(cert))
            throw new InvalidOperationException(
                $"Certificat {tp} ({configKey}) hors validité (du {cert.NotBefore} au {cert.NotAfter}).");

        return cert;
    }

    /// <summary>Ouvre la clé privée et signe un bloc de test : échoue si le compte n'a pas accès à la clé.</summary>
    private static bool CanSignWithPrivateKey(X509Certificate2 cert, out string? error)
    {
        error = null;
        byte[] data = [1, 2, 3];
        try
        {
            using var rsa = cert.GetRSAPrivateKey();
            if (rsa is not null)
            {
                rsa.SignData(data, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
                return true;
            }

            using var ecdsa = cert.GetECDsaPrivateKey();
            if (ecdsa is not null)
            {
                ecdsa.SignData(data, HashAlgorithmName.SHA256);
                return true;
            }

            error = "type de clé non pris en charge (RSA ou ECDSA attendu)";
            return false;
        }
        catch (CryptographicException ex)
        {
            error = ex.Message.Trim();
            return false;
        }
    }

    private static X509Certificate2? Find(StoreLocation location, string thumbprint)
    {
        try
        {
            using var store = new X509Store(StoreName.My, location);
            store.Open(OpenFlags.ReadOnly | OpenFlags.OpenExistingOnly);
            // validOnly: false : les dates sont vérifiées par Load, la chaîne n'a pas à être approuvée localement
            return store.Certificates.Find(X509FindType.FindByThumbprint, thumbprint, validOnly: false)
                .OfType<X509Certificate2>().FirstOrDefault();
        }
        catch (CryptographicException)
        {
            // Magasin inaccessible (ex. CurrentUser d'un pool IIS sans profil chargé)
            return null;
        }
    }
}
