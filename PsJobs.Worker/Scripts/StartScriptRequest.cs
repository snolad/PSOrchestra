namespace PsJobs.Worker.Scripts;

/// <summary>Corps optionnel de POST /scripts/{name}.</summary>
/// <param name="Version">"7" ou "5.1" ; par défaut Scripts:DefaultVersion.</param>
/// <param name="Parameters">Paramètres passés au script (-Nom valeur).</param>
public record StartScriptRequest(string? Version, Dictionary<string, string>? Parameters);
