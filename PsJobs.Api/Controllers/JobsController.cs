using Microsoft.AspNetCore.Mvc;
using PsJobs.Api.Services;

namespace PsJobs.Api.Controllers;

[ApiController]
[Route("jobs")]
public class JobsController(WorkerClient worker) : ControllerBase
{
    /// <summary>Renvoie l'état d'un job, son code retour et la sortie du script.</summary>
    /// <param name="id">Identifiant du job.</param>
    [HttpGet("{id}")]
    [ProducesResponseType(StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    [ProducesResponseType(StatusCodes.Status404NotFound)]
    [ProducesResponseType(StatusCodes.Status503ServiceUnavailable)]
    public Task<IActionResult> Get(string id) => worker.GetJobAsync(id);
}
