using System.Diagnostics.CodeAnalysis;
using System.Text.RegularExpressions;

namespace PSOController.API.Services;

/// <summary>Un Worker cible : son nom (préfixe des routes et des ids de job) et son adresse.</summary>
public record WorkerTarget(string Name, Uri BaseUri);

/// <summary>
/// Liste des Workers, lue dans la section "Workers" de appsettings.json :
/// <code>"Workers": { "default": "http://localhost:5080/", "messaging": "http://localhost:5080/messaging/" }</code>
/// Les ids de job exposés par l'API sont préfixés par le nom du Worker : "messaging-42".
/// </summary>
public partial class WorkerRegistry
{
    public const string DefaultWorker = "default";

    // Pas de '-' dans les noms : c'est le séparateur des ids de job.
    [GeneratedRegex("^[a-z0-9_]+$")]
    private static partial Regex NameRegex();

    private readonly Dictionary<string, WorkerTarget> _workers = new(StringComparer.OrdinalIgnoreCase);

    public WorkerRegistry(IConfiguration config)
    {
        var entries = config.GetSection("Workers").Get<Dictionary<string, string>>() ?? [];

        // Compatibilité avec l'ancienne configuration à un seul Worker
        if (entries.Count == 0 && config["WorkerUrl"] is { Length: > 0 } legacy)
            entries[DefaultWorker] = legacy;

        if (entries.Count == 0)
            throw new InvalidOperationException("Aucun Worker configuré : renseigner la section 'Workers'.");

        foreach (var (rawName, url) in entries)
        {
            var name = rawName.ToLowerInvariant();
            if (!NameRegex().IsMatch(name))
                throw new InvalidOperationException(
                    $"Nom de Worker invalide : '{rawName}' (lettres, chiffres et '_' uniquement).");

            // Le '/' final est indispensable : sans lui, "scripts/x" remplacerait le dernier segment
            // (http://host/messaging + scripts/x => http://host/scripts/x).
            var withSlash = url.EndsWith('/') ? url : url + "/";
            if (!Uri.TryCreate(withSlash, UriKind.Absolute, out var uri))
                throw new InvalidOperationException($"Adresse invalide pour le Worker '{rawName}' : '{url}'.");

            _workers[name] = new WorkerTarget(name, uri);
        }
    }

    public IEnumerable<string> Names => _workers.Keys.Order();

    public bool TryGet(string name, [NotNullWhen(true)] out WorkerTarget? worker) =>
        _workers.TryGetValue(name, out worker);

    public static string FormatJobId(string worker, string localId) => $"{worker}-{localId}";

    /// <summary>"messaging-42" → Worker "messaging", job "42". Sans préfixe, Worker "default".</summary>
    public bool TryParseJobId(string jobId, [NotNullWhen(true)] out WorkerTarget? worker, out string localId)
    {
        var dash = jobId.IndexOf('-');
        var name = dash < 0 ? DefaultWorker : jobId[..dash];
        localId = dash < 0 ? jobId : jobId[(dash + 1)..];
        return TryGet(name, out worker) & localId.Length > 0;
    }
}
