namespace PSOController.API.Models;

/// <summary>Options de lancement d'un script (corps facultatif).</summary>
public class StartScriptRequest
{
    /// <summary>Version de PowerShell : "7" ou "5.1". Si absent, la version par défaut du Worker.</summary>
    /// <example>5.1</example>
    public string? Version { get; set; }

    /// <summary>Paramètres passés au script, sous la forme -Nom valeur.</summary>
    public Dictionary<string, string>? Parameters { get; set; }
}
