using Microsoft.AspNetCore.Mvc;
using PSOController.API.Filters;
using PSOController.API.Models;
using PSOController.API.Services;

namespace PSOController.API.Controllers;

[ApiController]
[Route("scripts")]
[ServiceFilter<LaunchRateLimitFilter>]
public class ScriptsController(WorkerClient worker) : ControllerBase
{
    /// <summary>Lance un script sur le Worker par défaut (identité par défaut).</summary>
    /// <remarks>Équivalent à POST /scripts/default/{name}. Voir cette route pour le détail.</remarks>
    /// <param name="name">Nom du script, sans extension (ex. "hello").</param>
    /// <param name="wait">Attente maximale en secondes (mode hybride, 60 max par défaut).</param>
    /// <param name="request">Version de PowerShell et paramètres (facultatif).</param>
    [HttpPost("{name}")]
    [ProducesResponseType(StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status202Accepted)]
    [ProducesResponseType(StatusCodes.Status400BadRequest)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    [ProducesResponseType(StatusCodes.Status403Forbidden)]
    [ProducesResponseType(StatusCodes.Status404NotFound)]
    [ProducesResponseType(StatusCodes.Status429TooManyRequests)]
    [ProducesResponseType(StatusCodes.Status503ServiceUnavailable)]
    public Task<IActionResult> Start(string name, [FromQuery] int? wait,
        [FromBody] StartScriptRequest? request) =>
        worker.StartScriptAsync(WorkerRegistry.DefaultWorker, name, wait, request ?? new());

    /// <summary>Lance un script sur un Worker précis, donc sous l'identité de son pool IIS.</summary>
    /// <remarks>
    /// Le script doit exister dans le dossier des scripts de ce Worker (nom sans ".ps1").
    ///
    /// - Sans `wait` : réponse 202 immédiate avec l'id du job ; suivre avec GET /jobs/{id}.
    /// - Avec `wait=N` : le job passe en file prioritaire et l'appel attend jusqu'à N secondes.
    ///   200 avec le résultat si le script a fini à temps, sinon 202 avec l'id du job.
    ///
    /// L'id renvoyé est préfixé par le nom du Worker (ex. "messaging-42").
    ///
    /// Surcharge : 429 si ce certificat dépasse son quota de lancements par minute, 503 si la file du Worker
    /// est pleine. Dans les deux cas, l'en-tête Retry-After donne le délai d'attente en secondes.
    /// </remarks>
    /// <param name="workerName">Nom du Worker (ex. "default", "messaging").</param>
    /// <param name="name">Nom du script, sans extension.</param>
    /// <param name="wait">Attente maximale en secondes (mode hybride, 60 max par défaut).</param>
    /// <param name="request">Version de PowerShell et paramètres (facultatif).</param>
    [HttpPost("{workerName}/{name}")]
    [ProducesResponseType(StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status202Accepted)]
    [ProducesResponseType(StatusCodes.Status400BadRequest)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    [ProducesResponseType(StatusCodes.Status403Forbidden)]
    [ProducesResponseType(StatusCodes.Status404NotFound)]
    [ProducesResponseType(StatusCodes.Status429TooManyRequests)]
    [ProducesResponseType(StatusCodes.Status503ServiceUnavailable)]
    public Task<IActionResult> StartOn(string workerName, string name, [FromQuery] int? wait,
        [FromBody] StartScriptRequest? request) =>
        worker.StartScriptAsync(workerName, name, wait, request ?? new());
}
