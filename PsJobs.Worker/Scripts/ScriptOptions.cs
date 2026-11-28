namespace PsJobs.Worker.Scripts;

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
}
