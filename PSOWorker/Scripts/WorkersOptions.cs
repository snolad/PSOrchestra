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

    /// <summary>
    /// Jobs en attente au maximum, toutes files confondues (hors scripts en cours). Au-delà, les nouveaux
    /// lancements reçoivent 503 avec Retry-After. 0 : pas de limite.
    /// </summary>
    public int MaxQueued { get; set; } = 100;

    /// <summary>Délai conseillé au client (Retry-After, en secondes) quand la file est pleine.</summary>
    public const int RetryAfterSeconds = 30;
}
