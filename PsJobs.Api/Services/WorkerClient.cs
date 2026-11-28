using Microsoft.AspNetCore.Mvc;
using PsJobs.Api.Models;

namespace PsJobs.Api.Services;

/// <summary>Relaie les appels vers le Worker et renvoie sa réponse telle quelle.</summary>
public class WorkerClient(HttpClient http)
{
    public Task<IActionResult> StartScriptAsync(string name, StartScriptRequest request) =>
        RelayAsync(() => http.PostAsJsonAsync($"scripts/{Uri.EscapeDataString(name)}", request));

    public Task<IActionResult> GetJobAsync(string id) =>
        RelayAsync(() => http.GetAsync($"jobs/{Uri.EscapeDataString(id)}"));

    private static async Task<IActionResult> RelayAsync(Func<Task<HttpResponseMessage>> call)
    {
        try
        {
            using var r = await call();
            return new ContentResult
            {
                Content = await r.Content.ReadAsStringAsync(),
                ContentType = "application/json",
                StatusCode = (int)r.StatusCode,
            };
        }
        catch (HttpRequestException)
        {
            return new ObjectResult(new ProblemDetails
            {
                Title = "Worker injoignable",
                Status = StatusCodes.Status503ServiceUnavailable,
            })
            { StatusCode = StatusCodes.Status503ServiceUnavailable };
        }
    }
}
