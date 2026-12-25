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

    /// <summary>Clé de <see cref="Secrets"/> dont les secrets sont injectés dans tous les scripts.</summary>
    public const string AllScripts = "*";

    /// <summary>
    /// Secrets Vault injectés par script : nom du script (sans .ps1) → noms logiques de Vault:Secrets.
    /// La clé "*" vaut pour tous les scripts ; un script reçoit ces secrets communs plus les siens.
    /// Chaque clé d'un secret devient une variable d'environnement PSO_SECRET_&lt;SECRET&gt;_&lt;CLE&gt;.
    /// </summary>
    public Dictionary<string, string[]> Secrets { get; set; } = [];

    /// <summary>Secrets communs ("*") puis ceux du script (nom insensible à la casse, comme les fichiers Windows).</summary>
    public string[] SecretsFor(string script) =>
        Secrets
            .Where(s => s.Key == AllScripts || string.Equals(s.Key, script, StringComparison.OrdinalIgnoreCase))
            .OrderBy(s => s.Key == AllScripts ? 0 : 1)
            .SelectMany(s => s.Value ?? [])
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToArray();
}
