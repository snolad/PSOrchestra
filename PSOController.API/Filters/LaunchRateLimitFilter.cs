using System.Globalization;
using System.Threading.RateLimiting;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Filters;
using PSOrchestra.Common.Security;

namespace PSOController.API.Filters;

/// <summary>
/// Limite le nombre de lancements de scripts par minute et par certificat client
/// (RateLimit:LaunchesPerMinute, 60 par défaut, 0 pour désactiver). Au-delà : 429 avec Retry-After.
/// </summary>
/// <remarks>
/// Filtre de ressource plutôt que le middleware UseRateLimiter : il s'exécute après ClientCertificateFilter,
/// donc uniquement pour des certificats acceptés. Compteurs en mémoire, remis à zéro au redémarrage de l'API.
/// </remarks>
public sealed class LaunchRateLimitFilter : IAsyncResourceFilter, IDisposable
{
    public const string ConfigKey = "RateLimit:LaunchesPerMinute";
    public const int DefaultLimit = 60;

    private static readonly TimeSpan Window = TimeSpan.FromMinutes(1);

    private readonly int _limit;
    private readonly PartitionedRateLimiter<string>? _limiter;
    private readonly ILogger<LaunchRateLimitFilter> _logger;

    public LaunchRateLimitFilter(IConfiguration config, ILogger<LaunchRateLimitFilter> logger)
    {
        _logger = logger;
        _limit = config.GetValue(ConfigKey, DefaultLimit);
        if (_limit <= 0) return;

        // Fenêtre glissante : pas de double rafale possible à la jonction de deux minutes
        _limiter = PartitionedRateLimiter.Create<string, string>(thumbprint =>
            RateLimitPartition.GetSlidingWindowLimiter(thumbprint, _ => new SlidingWindowRateLimiterOptions
            {
                PermitLimit = _limit,
                Window = Window,
                SegmentsPerWindow = 6,
                QueueLimit = 0,
            }));
    }

    public async Task OnResourceExecutionAsync(ResourceExecutingContext context, ResourceExecutionDelegate next)
    {
        if (_limiter is not null)
        {
            var http = context.HttpContext;
            var cert = await ClientCertificateValidator.GetClientCertificateAsync(http);
            using var lease = _limiter.AttemptAcquire(ClientCertificateValidator.Normalize(cert?.Thumbprint));
            if (!lease.IsAcquired)
            {
                var delay = lease.TryGetMetadata(MetadataName.RetryAfter, out var retry) ? retry : Window;
                var seconds = Math.Max(1, (int)Math.Ceiling(delay.TotalSeconds));
                _logger.LogWarning("Requête {Path} refusée : plus de {Limit} lancements par minute pour {Subject}.",
                    http.Request.Path, _limit, cert?.Subject);

                http.Response.Headers.RetryAfter = seconds.ToString(CultureInfo.InvariantCulture);
                context.Result = new ObjectResult(new ProblemDetails
                {
                    Title = $"Trop de lancements : {_limit} par minute au maximum pour ce certificat.",
                    Status = StatusCodes.Status429TooManyRequests,
                }) { StatusCode = StatusCodes.Status429TooManyRequests };
                return;
            }
        }
        await next();
    }

    public void Dispose() => _limiter?.Dispose();
}
