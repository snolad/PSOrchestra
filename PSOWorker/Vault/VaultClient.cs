using System.Collections.Concurrent;
using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using Microsoft.Extensions.Options;
using PSOrchestra.Common.Security;

namespace PSOWorker.Vault;

/// <summary>
/// Lit des secrets KV dans HashiCorp Vault, avec authentification par certificat client.
/// Le token et les secrets sont gardés en mémoire ; rien n'est journalisé ni écrit sur disque.
/// </summary>
public sealed class VaultClient(IOptions<VaultOptions> options, IHttpClientFactory httpFactory, ILogger<VaultClient> logger)
{
    public const string HttpClientName = "vault";
    public const string CertificateConfigKey = "Vault:Auth:CertificateThumbprint";

    private readonly VaultOptions _opt = options.Value;
    private readonly SemaphoreSlim _loginLock = new(1, 1);
    private readonly ConcurrentDictionary<string, CachedSecret> _cache = new(StringComparer.OrdinalIgnoreCase);
    private string? _token;
    private DateTimeOffset _tokenExpires;

    private sealed record CachedSecret(IReadOnlyDictionary<string, string> Values, DateTimeOffset Expires);

    public bool IsConfigured => _opt.IsConfigured;

    /// <summary>Indique si un secret de ce nom est déclaré dans Vault:Secrets.</summary>
    public bool IsDeclared(string name) => FindSecret(name) is not null;

    /// <summary>
    /// Renvoie les couples clé/valeur du secret <paramref name="name"/> (nom logique de Vault:Secrets).
    /// Les valeurs non textuelles (nombres, objets…) sont renvoyées en JSON.
    /// </summary>
    public async Task<IReadOnlyDictionary<string, string>> GetSecretAsync(string name, CancellationToken ct = default)
    {
        if (!IsConfigured)
            throw new InvalidOperationException($"Vault n'est pas configuré (Vault:Url) : impossible de lire le secret '{name}'.");

        var def = FindSecret(name)
            ?? throw new InvalidOperationException($"Secret '{name}' non déclaré dans Vault:Secrets.");

        if (_cache.TryGetValue(name, out var cached) && cached.Expires > DateTimeOffset.UtcNow)
            return cached.Values;

        var values = await ReadAsync(name, def, ct);
        if (_opt.CacheMinutes > 0)
            _cache[name] = new(values, DateTimeOffset.UtcNow.AddMinutes(_opt.CacheMinutes));
        return values;
    }

    /// <summary>Journalise l'état de la configuration au démarrage. Ne lève jamais d'exception.</summary>
    public void LogConfiguration()
    {
        if (!IsConfigured)
        {
            logger.LogInformation("Vault non configuré (Vault:Url vide) : aucun secret ne sera injecté.");
            return;
        }

        try
        {
            using var cert = ClientCertificateLoader.Load(_opt.Auth.CertificateThumbprint, CertificateConfigKey);
            logger.LogInformation("Vault {Url} (namespace {Namespace}) : certificat {Subject}, valide jusqu'au {NotAfter}, " +
                "{Count} secret(s) déclaré(s).", BaseUrl, string.IsNullOrWhiteSpace(_opt.Namespace) ? "aucun" : _opt.Namespace, cert.Subject, cert.NotAfter, _opt.Secrets.Count);
            if ((cert.NotAfter - DateTime.Now).TotalDays < 30)
                logger.LogWarning("Le certificat client Vault {Subject} expire le {NotAfter}.", cert.Subject, cert.NotAfter);
        }
        catch (Exception ex)
        {
            logger.LogError("Vault configuré mais inutilisable, les scripts qui ont besoin d'un secret échoueront : {Error}",
                ex.Message);
        }

        foreach (var (name, def) in _opt.Secrets)
        {
            if (string.IsNullOrWhiteSpace(def.Path))
                logger.LogError("Secret Vault '{Name}' : Path vide.", name);
            if (def.KvVersion is not (1 or 2))
                logger.LogError("Secret Vault '{Name}' : KvVersion doit valoir 1 ou 2.", name);
        }
    }

    /// <summary>
    /// Gestionnaire HTTP du client "vault" : certificat client et validation du certificat serveur.
    /// Lève une exception explicite si le certificat client est inutilisable (le job échoue avec ce message).
    /// </summary>
    public static HttpClientHandler CreateHandler(VaultOptions opt)
    {
        var handler = new HttpClientHandler { ClientCertificateOptions = ClientCertificateOption.Manual };
        handler.ClientCertificates.Add(ClientCertificateLoader.Load(opt.Auth.CertificateThumbprint, CertificateConfigKey));

        var pin = ClientCertificateValidator.Normalize(opt.ServerThumbprint);
        // Sans épinglage : validation Windows standard (chaîne approuvée, nom d'hôte, dates)
        if (pin.Length > 0)
            handler.ServerCertificateCustomValidationCallback = (_, cert, _, _) =>
                cert is not null && ClientCertificateValidator.Normalize(cert.Thumbprint) == pin;

        return handler;
    }

    private async Task<IReadOnlyDictionary<string, string>> ReadAsync(string name, VaultSecretOptions def, CancellationToken ct)
    {
        if (string.IsNullOrWhiteSpace(def.Path))
            throw new InvalidOperationException($"Secret '{name}' : Path vide dans Vault:Secrets.");
        if (def.KvVersion is not (1 or 2))
            throw new InvalidOperationException($"Secret '{name}' : KvVersion doit valoir 1 ou 2.");

        var url = def.KvVersion == 2
            ? $"{BaseUrl}/v1/{EscapePath(def.Mount)}/data/{EscapePath(def.Path)}"
            : $"{BaseUrl}/v1/{EscapePath(def.Mount)}/{EscapePath(def.Path)}";

        var http = CreateHttpClient();
        var response = await SendReadAsync(http, url, await GetTokenAsync(forceLogin: false, ct), ct);
        if (response.StatusCode == HttpStatusCode.Forbidden)
        {
            // Token expiré ou révoqué : nouvelle authentification, une seule fois
            response.Dispose();
            response = await SendReadAsync(http, url, await GetTokenAsync(forceLogin: true, ct), ct);
        }

        using (response)
        {
            if (response.StatusCode == HttpStatusCode.NotFound)
                throw new InvalidOperationException(
                    $"Secret '{name}' introuvable dans Vault ({def.Mount}/{def.Path}, KV v{def.KvVersion}).");
            await EnsureSuccessAsync(response, $"lecture du secret '{name}' ({def.Mount}/{def.Path})", ct);

            using var doc = JsonDocument.Parse(await response.Content.ReadAsStreamAsync(ct));
            var data = doc.RootElement.GetProperty("data");
            if (def.KvVersion == 2) data = data.GetProperty("data"); // KV v2 : { data: { data: {...}, metadata: {...} } }

            if (data.ValueKind != JsonValueKind.Object)
                throw new InvalidOperationException(
                    $"Secret '{name}' ({def.Mount}/{def.Path}) : aucune donnée (version supprimée ?).");

            return data.EnumerateObject().ToDictionary(
                p => p.Name,
                p => p.Value.ValueKind == JsonValueKind.String ? p.Value.GetString()! : p.Value.GetRawText(),
                StringComparer.OrdinalIgnoreCase);
        }
    }

    private Task<HttpResponseMessage> SendReadAsync(HttpClient http, string url, string token, CancellationToken ct)
    {
        var request = NewRequest(HttpMethod.Get, url);
        request.Headers.Add("X-Vault-Token", token);
        return http.SendAsync(request, ct);
    }

    private async Task<string> GetTokenAsync(bool forceLogin, CancellationToken ct)
    {
        if (!forceLogin && _token is not null && DateTimeOffset.UtcNow < _tokenExpires) return _token;

        await _loginLock.WaitAsync(ct);
        try
        {
            // Un autre job a pu se réauthentifier pendant l'attente
            if (!forceLogin && _token is not null && DateTimeOffset.UtcNow < _tokenExpires) return _token;

            var request = NewRequest(HttpMethod.Post, $"{BaseUrl}/v1/auth/{EscapePath(_opt.Auth.Mount)}/login");
            request.Content = JsonContent.Create(string.IsNullOrWhiteSpace(_opt.Auth.Role)
                ? new Dictionary<string, string>()
                : new Dictionary<string, string> { ["name"] = _opt.Auth.Role });

            using var response = await CreateHttpClient().SendAsync(request, ct);
            await EnsureSuccessAsync(response, $"authentification par certificat (auth/{_opt.Auth.Mount}, rôle {_opt.Auth.Role ?? "non précisé"})", ct);

            using var doc = JsonDocument.Parse(await response.Content.ReadAsStreamAsync(ct));
            var auth = doc.RootElement.GetProperty("auth");
            _token = auth.GetProperty("client_token").GetString()
                ?? throw new InvalidOperationException("Réponse de login Vault sans client_token.");

            // Renouvellement à 80 % de la durée de vie ; un token sans durée est quand même redemandé toutes les heures
            var lease = auth.TryGetProperty("lease_duration", out var l) && l.TryGetInt64(out var s) && s > 0 ? s : 3600;
            _tokenExpires = DateTimeOffset.UtcNow.AddSeconds(lease * 0.8);

            logger.LogInformation("Authentifié auprès de Vault (token valable {Lease} s).", lease);
            return _token;
        }
        finally
        {
            _loginLock.Release();
        }
    }

    private HttpClient CreateHttpClient()
    {
        var http = httpFactory.CreateClient(HttpClientName);
        http.Timeout = TimeSpan.FromSeconds(_opt.TimeoutSeconds);
        return http;
    }

    private HttpRequestMessage NewRequest(HttpMethod method, string url)
    {
        var request = new HttpRequestMessage(method, url);
        request.Headers.Add("X-Vault-Request", "true");
        if (!string.IsNullOrWhiteSpace(_opt.Namespace))
            request.Headers.Add("X-Vault-Namespace", _opt.Namespace);
        return request;
    }

    /// <summary>Lève une exception avec le code HTTP et les messages d'erreur de Vault (qui ne contiennent pas de secret).</summary>
    private static async Task EnsureSuccessAsync(HttpResponseMessage response, string operation, CancellationToken ct)
    {
        if (response.IsSuccessStatusCode) return;

        var detail = "";
        try
        {
            using var doc = JsonDocument.Parse(await response.Content.ReadAsStreamAsync(ct));
            if (doc.RootElement.TryGetProperty("errors", out var errors) && errors.ValueKind == JsonValueKind.Array)
                detail = " : " + string.Join(" ; ", errors.EnumerateArray().Select(e => e.ToString()));
        }
        catch (JsonException) { /* corps non JSON */ }

        throw new InvalidOperationException($"Vault, {operation} : HTTP {(int)response.StatusCode}{detail}");
    }

    private VaultSecretOptions? FindSecret(string name) =>
        _opt.Secrets.FirstOrDefault(s => string.Equals(s.Key, name, StringComparison.OrdinalIgnoreCase)).Value;

    /// <summary>Url sans "/" ni "/v1" final : on accepte "https://vault" comme "https://vault/v1".</summary>
    private string BaseUrl
    {
        get
        {
            var url = _opt.Url!.Trim().TrimEnd('/');
            return url.EndsWith("/v1", StringComparison.OrdinalIgnoreCase) ? url[..^3] : url;
        }
    }

    private static string EscapePath(string path) =>
        string.Join('/', path.Trim('/').Split('/').Select(Uri.EscapeDataString));
}
