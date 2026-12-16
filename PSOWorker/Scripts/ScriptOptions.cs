namespace PSOWorker.Scripts;

/// <summary>Section "Scripts" de appsettings.json.</summary>
public class ScriptOptions
{
    /// <summary>Dossier contenant les .ps1 autorisés (absolu, ou relatif au dossier de l'application).</summary>
    public string Path { get; set; } = "scripts";

    /// <summary>Version utilisée quand la requête n'en précise pas : "7" ou "5.1".</summary>
    public string DefaultVersion { get; set; } = "7";

    /// <summary>Exécutable de PowerShell 7.</summary>
    public string Pwsh7 { get; set; } = "pwsh.exe";

    /// <summary>Exécutable de Windows PowerShell 5.1.</summary>
    public string Pwsh51 { get; set; } = "powershell.exe";

    /// <summary>Durée maximale d'un script ; au-delà, il est tué et le job passe en échec.</summary>
    public int TimeoutMinutes { get; set; } = 60;

    /// <summary>
    /// Secrets Vault injectés par script : nom du script (sans .ps1) → noms logiques de Vault:Secrets.
    /// Chaque clé d'un secret devient une variable d'environnement PSO_SECRET_&lt;SECRET&gt;_&lt;CLE&gt;.
    /// </summary>
    public Dictionary<string, string[]> Secrets { get; set; } = [];

    /// <summary>Secrets déclarés pour un script (nom insensible à la casse, comme les fichiers Windows).</summary>
    public string[] SecretsFor(string script) =>
        Secrets.FirstOrDefault(s => string.Equals(s.Key, script, StringComparison.OrdinalIgnoreCase)).Value ?? [];
}
