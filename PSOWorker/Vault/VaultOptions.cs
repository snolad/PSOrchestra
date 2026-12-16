namespace PSOWorker.Vault;

/// <summary>
/// Section "Vault" de appsettings.json : lecture de secrets HashiCorp Vault, injectés dans les scripts
/// en variables d'environnement. Sans <see cref="Url"/>, Vault est désactivé et le Worker fonctionne normalement.
/// </summary>
public class VaultOptions
{
    public const string Section = "Vault";

    /// <summary>Adresse du Vault, ex. https://hvault.domaine.local (un "/v1" final est toléré).</summary>
    public string? Url { get; set; }

    /// <summary>Namespace Vault Enterprise (en-tête X-Vault-Namespace). Vide : aucun.</summary>
    public string? Namespace { get; set; }

    /// <summary>
    /// Empreinte attendue du certificat serveur du Vault (épinglage, chaîne non vérifiée).
    /// Vide : le certificat doit être approuvé par le serveur du Worker (chaîne, nom d'hôte, dates).
    /// </summary>
    public string? ServerThumbprint { get; set; }

    public VaultAuthOptions Auth { get; set; } = new();

    /// <summary>Durée de conservation en mémoire d'un secret lu (minutes). 0 : relu à chaque exécution.</summary>
    public int CacheMinutes { get; set; } = 5;

    /// <summary>Délai maximal d'un appel au Vault (secondes).</summary>
    public int TimeoutSeconds { get; set; } = 30;

    /// <summary>Secrets disponibles : nom logique → emplacement dans Vault.</summary>
    public Dictionary<string, VaultSecretOptions> Secrets { get; set; } = [];

    public bool IsConfigured => !string.IsNullOrWhiteSpace(Url);
}

/// <summary>Authentification par certificat client (méthode "cert" de Vault).</summary>
public class VaultAuthOptions
{
    /// <summary>Point de montage de la méthode d'authentification (POST /v1/auth/{Mount}/login).</summary>
    public string Mount { get; set; } = "cert";

    /// <summary>Nom du rôle cert (champ "name" du login). Vide : Vault essaie tous les rôles correspondant au certificat.</summary>
    public string? Role { get; set; }

    /// <summary>Empreinte du certificat client, cherché dans LocalMachine\My puis CurrentUser\My.</summary>
    public string? CertificateThumbprint { get; set; }
}

/// <summary>Emplacement d'un secret dans un moteur KV.</summary>
public class VaultSecretOptions
{
    /// <summary>Point de montage du moteur KV, ex. "secret".</summary>
    public string Mount { get; set; } = "secret";

    /// <summary>Chemin du secret dans le moteur, ex. "profiles/toto" (sans "data/").</summary>
    public string Path { get; set; } = "";

    /// <summary>Version du moteur KV : 2 (lecture sur {Mount}/data/{Path}) ou 1 (lecture sur {Mount}/{Path}).</summary>
    public int KvVersion { get; set; } = 2;
}
