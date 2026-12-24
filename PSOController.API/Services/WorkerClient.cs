using System.Security.Authentication;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.AspNetCore.Mvc;
using PSOController.API.Models;

namespace PSOController.API.Services;

/// <summary>Relaie les appels vers le bon Worker et renvoie sa réponse, avec des ids de job préfixés.</summary>
public class WorkerClient(HttpClient http, WorkerRegistry registry, IHttpContextAccessor context,
    ILogger<WorkerClient> logger)
{
    public Task<IActionResult> StartScriptAsync(string worker, string name, int? wait, StartScriptRequest request)
    {
        if (!registry.TryGet(worker, out var target))
            return Task.FromResult<IActionResult>(Problem(404, $"Worker '{worker}' inconnu. Workers disponibles : {string.Join(", ", registry.Names)}."));

        var path = $"scripts/{Uri.EscapeDataString(name)}" + (wait is null ? "" : $"?wait={wait}");
        return RelayAsync(target, () => http.PostAsJsonAsync(new Uri(target.BaseUri, path), request));
    }

    public Task<IActionResult> GetJobAsync(string jobId)
    {
        if (!registry.TryParseJobId(jobId, out var target, out var localId))
            return Task.FromResult<IActionResult>(Problem(404, $"Job '{jobId}' introuvable : Worker inconnu."));

        return RelayAsync(target, () => http.GetAsync(new Uri(target.BaseUri, $"jobs/{Uri.EscapeDataString(localId)}")));
    }

    private async Task<IActionResult> RelayAsync(WorkerTarget target, Func<Task<HttpResponseMessage>> call)
    {
        try
        {
            using var r = await call();

            // 401/403 du Worker = c'est l'API qui est refusée, pas le client : ne pas les relayer tels quels,
            // le client croirait que son propre certificat est en cause.
            if (r.StatusCode is System.Net.HttpStatusCode.Unauthorized or System.Net.HttpStatusCode.Forbidden)
            {
                logger.LogError("Le Worker {Worker} ({Url}) a refusé l'API : {Status}. Vérifier le certificat client " +
                    "de l'API (WorkerAuth) et la liste ClientCertificate:Thumbprints du Worker.",
                    target.Name, target.BaseUri, (int)r.StatusCode);
                return Problem(502, $"Le Worker '{target.Name}' a refusé l'authentification de l'API.");
            }

            var content = await r.Content.ReadAsStringAsync();
            if (r.IsSuccessStatusCode) content = PrefixJobId(content, target.Name);

            // File du Worker pleine (503) : le délai conseillé doit parvenir au client
            if (r.Headers.RetryAfter is { } retryAfter && context.HttpContext is { } ctx)
                ctx.Response.Headers.RetryAfter = retryAfter.ToString();

            return new ContentResult
            {
                Content = content,
                ContentType = r.Content.Headers.ContentType?.ToString() ?? "application/json",
                StatusCode = (int)r.StatusCode,
            };
        }
        catch (HttpRequestException ex) when (ex.InnerException is AuthenticationException)
        {
            // Le détail (empreinte reçue, erreur de chaîne) est journalisé par WorkerRegistry.ValidateServerCertificate
            logger.LogError(ex, "Connexion TLS au Worker {Worker} ({Url}) impossible.", target.Name, target.BaseUri);
            return Problem(502, $"Connexion sécurisée au Worker '{target.Name}' impossible (certificat).");
        }
        catch (HttpRequestException ex)
        {
            // Le message de premier niveau est souvent générique ("An error occurred while sending the request") :
            // la cause réelle (proxy, connexion coupée, TLS…) est dans les exceptions internes.
            logger.LogWarning(ex, "Worker {Worker} ({Url}) injoignable : {Error}", target.Name, target.BaseUri, Describe(ex));
            return Problem(503, $"Worker '{target.Name}' injoignable.");
        }
    }

    /// <summary>Remplace "id": "42" par "id": "messaging-42" et ajoute "worker": "messaging".</summary>
    private static string PrefixJobId(string content, string worker)
    {
        try
        {
            if (JsonNode.Parse(content) is JsonObject obj && obj["id"] is JsonValue id)
            {
                obj["id"] = WorkerRegistry.FormatJobId(worker, id.ToString());
                obj["worker"] = worker;
                return obj.ToJsonString(JsonOptions);
            }
        }
        catch (JsonException) { /* réponse non JSON : relayée telle quelle */ }
        return content;
    }

    // Garde les accents lisibles ("envoyé" plutôt que "envoyé")
    private static readonly JsonSerializerOptions JsonOptions =
        new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    /// <summary>Messages de l'exception et de ses causes internes, sur une ligne : "A → B → C".</summary>
    private static string Describe(Exception ex)
    {
        var messages = new List<string>();
        for (var e = ex; e is not null; e = e.InnerException)
        {
            var m = e.Message.Trim();
            if (e is System.Net.Sockets.SocketException se) m += $" (SocketError {se.SocketErrorCode})";
            if (m.Length > 0 && !messages.Contains(m)) messages.Add(m);
        }
        return string.Join(" → ", messages);
    }

    private static ObjectResult Problem(int status, string title) =>
        new(new ProblemDetails { Title = title, Status = status }) { StatusCode = status };
}
