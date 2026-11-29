using Microsoft.OpenApi.Models;
using PSOController.API.Filters;
using PSOController.API.Services;

var builder = WebApplication.CreateBuilder(args);

builder.Services.AddControllers(o => o.Filters.Add<ApiKeyFilter>());

builder.Services.AddSingleton<WorkerRegistry>();
builder.Services.AddHttpClient<WorkerClient>();

builder.Services.AddEndpointsApiExplorer();
builder.Services.AddSwaggerGen(o =>
{
    o.SwaggerDoc("v1", new OpenApiInfo { Title = "PSOrchestra API", Version = "v1" });

    var xml = Path.Combine(AppContext.BaseDirectory, "PSOController.API.xml");
    if (File.Exists(xml)) o.IncludeXmlComments(xml);

    // Permet de saisir la clé via le bouton "Authorize" de Swagger UI
    o.AddSecurityDefinition("ApiKey", new OpenApiSecurityScheme
    {
        Name = ApiKeyFilter.HeaderName,
        In = ParameterLocation.Header,
        Type = SecuritySchemeType.ApiKey,
        Description = "Clé d'API envoyée dans l'en-tête X-Api-Key",
    });
    o.AddSecurityRequirement(new OpenApiSecurityRequirement
    {
        [new OpenApiSecurityScheme
        {
            Reference = new OpenApiReference { Type = ReferenceType.SecurityScheme, Id = "ApiKey" },
        }] = Array.Empty<string>(),
    });
});

var app = builder.Build();

// Valide la section "Workers" dès le démarrage plutôt qu'à la première requête
app.Services.GetRequiredService<WorkerRegistry>();

app.UseSwagger();
app.UseSwaggerUI();

app.MapControllers();

app.Run();
