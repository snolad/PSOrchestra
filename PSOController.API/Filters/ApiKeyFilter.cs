using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Filters;

namespace PSOController.API.Filters;

/// <summary>Refuse toute requête dont l'en-tête X-Api-Key ne correspond pas à la configuration.</summary>
public class ApiKeyFilter(IConfiguration config) : IAuthorizationFilter
{
    public const string HeaderName = "X-Api-Key";

    private readonly string _apiKey = config["ApiKey"]
        ?? throw new InvalidOperationException("La clé de configuration 'ApiKey' est manquante.");

    public void OnAuthorization(AuthorizationFilterContext context)
    {
        if (context.HttpContext.Request.Headers[HeaderName] != _apiKey)
            context.Result = new UnauthorizedResult();
    }
}
