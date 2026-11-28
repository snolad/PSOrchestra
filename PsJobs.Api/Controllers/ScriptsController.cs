using Microsoft.AspNetCore.Mvc;
using PsJobs.Api.Models;
using PsJobs.Api.Services;

namespace PsJobs.Api.Controllers;

[ApiController]
[Route("scripts")]
public class ScriptsController(WorkerClient worker) : ControllerBase
{
    /// <summary>Met un script PowerShell en file d'exécution et renvoie l'id du job.</summary>
    /// <remarks>
    /// Le script doit exister dans le dossier des scripts du Worker (nom sans ".ps1").
    /// La réponse arrive immédiatement ; suivre l'exécution avec GET /jobs/{id}.
    /// </remarks>
    /// <param name="name">Nom du script, sans extension (ex. "hello").</param>
    /// <param name="request">Version de PowerShell et paramètres (facultatif).</param>
    [HttpPost("{name}")]
    [ProducesResponseType(StatusCodes.Status202Accepted)]
    [ProducesResponseType(StatusCodes.Status400BadRequest)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    [ProducesResponseType(StatusCodes.Status404NotFound)]
    [ProducesResponseType(StatusCodes.Status503ServiceUnavailable)]
    public Task<IActionResult> Start(string name, [FromBody] StartScriptRequest? request) =>
        worker.StartScriptAsync(name, request ?? new());
}
