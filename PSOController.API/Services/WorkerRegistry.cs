using System.Diagnostics.CodeAnalysis;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
using System.Text.RegularExpressions;
using PSOrchestra.Common.Security;

namespace PSOController.API.Services;

/// <summary>
/// Un Worker cible : son nom (préfixe des routes et des ids de job), son adresse et,
/// en HTTPS, l'empreinte attendue de son certificat serveur (épinglage).
/// </summary>
public record WorkerTarget(string Name, Uri BaseUri, string? ServerThumbprint);

/// <summary>
/// Liste des Workers, lue dans la section "Workers" de appsettings.json. Deux formes possibles :
/// <code>
/// "Workers": {
///   "default": "http://localhost:5080/",
///   "corp":    { "Url": "https://wrk01.corp.local/", "ServerThumbprint": "A1B2..." }
/// }
/// </code>
/// Les ids de job exposés par l'API sont préfixés par le nom du Worker : "corp-42".
/// </summary>
public partial class WorkerRegistry
{
    public const string DefaultWorker = "default";

    // Pas de '-' dans les noms : c'est le séparateur des ids de job.
    [GeneratedRegex("^[a-z0-9_]+$")]
    private static partial Regex NameRegex();

    private readonly Dictionary<string, WorkerTarget> _workers = new(StringComparer.OrdinalIgnoreCase);

    // Empreinte épinglée par "hôte:port". HttpClient réutilise une connexion TLS pour toutes
    // les requêtes vers un même hôte:port : l'épinglage ne peut donc pas être plus fin.
    private readonly Dictionary<string, string> _pins = new(StringComparer.OrdinalIgnoreCase);

    private readonly ILogger<WorkerRegistry> _logger;

    public WorkerRegistry(IConfiguration config, ILogger<WorkerRegistry> logger)
    {
        _logger = logger;
        var section = config.GetSection("Workers");
        var entries = section.GetChildren().ToList();

        // Forme objet prioritaire : une variable d'environnement Workers__x__Url (web.config)
        // peut ainsi surcharger un Worker déclaré en chaîne dans appsettings.json.
        foreach (var entry in entries)
            Add(entry.Key, entry["Url"] ?? entry.Value, entry["ServerThumbprint"]);

        // Compatibilité avec l'ancienne configuration à un seul Worker
        if (entries.Count == 0 && config["WorkerUrl"] is { Length: > 0 } legacy)
            Add(DefaultWorker, legacy, null);

        if (_workers.Count == 0)
            throw new InvalidOperationException("Aucun Worker configuré : renseigner la section 'Workers'.");
    }

    private void Add(string rawName, string? url, string? serverThumbprint)
    {
        var name = rawName.ToLowerInvariant();
        if (!NameRegex().IsMatch(name))
            throw new InvalidOperationException(
                $"Nom de Worker invalide : '{rawName}' (lettres, chiffres et '_' uniquement).");

        if (string.IsNullOrWhiteSpace(url))
            throw new InvalidOperationException($"Adresse manquante pour le Worker '{rawName}' (clé 'Url').");

        // Le '/' final est indispensable : sans lui, "scripts/x" remplacerait le dernier segment
        // (http://host/messaging + scripts/x => http://host/scripts/x).
        var withSlash = url.EndsWith('/') ? url : url + "/";
        if (!Uri.TryCreate(withSlash, UriKind.Absolute, out var uri) || (uri.Scheme != "http" && uri.Scheme != "https"))
            throw new InvalidOperationException($"Adresse invalide pour le Worker '{rawName}' : '{url}'.");

        var pin = ClientCertificateValidator.Normalize(serverThumbprint);
        if (pin.Length == 0)
        {
            pin = null;
        }
        else
        {
            if (uri.Scheme != Uri.UriSchemeHttps)
                throw new InvalidOperationException(
                    $"Worker '{rawName}' : ServerThumbprint n'a de sens qu'avec une adresse https.");

            if (_pins.TryGetValue(uri.Authority, out var existing) && existing != pin)
                throw new InvalidOperationException(
                    $"Worker '{rawName}' : une autre empreinte est déjà déclarée pour {uri.Authority}. " +
                    "Les Workers d'un même hôte:port partagent le même certificat serveur.");
            _pins[uri.Authority] = pin;
        }

        _workers[name] = new WorkerTarget(name, uri, pin);
    }

    public IEnumerable<string> Names => _workers.Keys.Order();

    public IEnumerable<WorkerTarget> All => _workers.Values;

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

    /// <summary>
    /// Validation du certificat serveur d'un Worker (callback de HttpClientHandler).
    /// <list type="bullet">
    /// <item>Empreinte épinglée pour cet hôte:port : seule cette empreinte est acceptée, la chaîne
    /// n'est pas vérifiée (certificat autosigné ou AC d'un autre domaine AD).</item>
    /// <item>Sinon : validation Windows standard (chaîne approuvée, nom d'hôte, dates).</item>
    /// </list>
    /// </summary>
    public bool ValidateServerCertificate(HttpRequestMessage request, X509Certificate2? cert,
        X509Chain? chain, SslPolicyErrors errors)
    {
        var authority = request.RequestUri?.Authority ?? "";

        if (!_pins.TryGetValue(authority, out var pin))
        {
            if (errors == SslPolicyErrors.None) return true;
            _logger.LogError("Certificat serveur de {Authority} refusé : {Errors}. " +
                "Le rendre approuvé ou déclarer son empreinte (ServerThumbprint).", authority, errors);
            return false;
        }

        if (cert is not null && ClientCertificateValidator.Normalize(cert.Thumbprint) == pin
            && ClientCertificateValidator.IsInValidityPeriod(cert))
            return true;

        _logger.LogError("Certificat serveur de {Authority} refusé : {Subject} ({Thumbprint}, valide du {NotBefore} au {NotAfter}) " +
            "ne correspond pas à l'empreinte épinglée {Pin} ou est hors validité.",
            authority, cert?.Subject, ClientCertificateValidator.Normalize(cert?.Thumbprint), cert?.NotBefore, cert?.NotAfter, pin);
        return false;
    }
}
