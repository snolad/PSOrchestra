namespace PSOWorker.Scripts;

/// <summary>Section "Workers" de appsettings.json : répartition des workers Hangfire.</summary>
public class WorkersOptions
{
    /// <summary>File des appels hybrides (?wait=), traitée en priorité.</summary>
    public const string InteractiveQueue = "interactive";

    /// <summary>File des appels asynchrones classiques.</summary>
    public const string DefaultQueue = "default";

    /// <summary>Workers réservés à la file "interactive" : toujours disponibles pour les appels hybrides.</summary>
    public int Reserved { get; set; } = 3;

    /// <summary>Workers généraux : traitent "interactive" en priorité, puis "default".</summary>
    public int General { get; set; } = 6;

    /// <summary>Attente maximale autorisée pour ?wait= (secondes).</summary>
    public int MaxWaitSeconds { get; set; } = 60;
}
