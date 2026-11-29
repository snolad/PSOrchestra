using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.AspNetCore.Mvc;
using PSOController.API.Models;

namespace PSOController.API.Services;

/// <summary>Relaie les appels vers le bon Worker et renvoie sa réponse, avec des ids de job préfixés.</summary>
public class WorkerClient(HttpClient http, WorkerRegistry registry)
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

    private static async Task<IActionResult> RelayAsync(WorkerTarget target, Func<Task<HttpResponseMessage>> call)
    {
        try
        {
            using var r = await call();
            var content = await r.Content.ReadAsStringAsync();
            if (r.IsSuccessStatusCode) content = PrefixJobId(content, target.Name);

            return new ContentResult
            {
                Content = content,
                ContentType = r.Content.Headers.ContentType?.ToString() ?? "application/json",
                StatusCode = (int)r.StatusCode,
            };
        }
        catch (HttpRequestException)
        {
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

    private static ObjectResult Problem(int status, string title) =>
        new(new ProblemDetails { Title = title, Status = status }) { StatusCode = status };
}
