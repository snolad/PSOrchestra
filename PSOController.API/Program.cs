using Microsoft.AspNetCore.Server.Kestrel.Https;
using Microsoft.OpenApi.Models;
using PSOController.API.Filters;
using PSOController.API.Services;

var builder = WebApplication.CreateBuilder(args);

// Hébergement Kestrel direct : demande un certificat client sur les endpoints HTTPS.
// La chaîne n'est pas validée ici : l'autorisation repose sur la liste d'empreintes (ClientCertificateFilter).
// Sous IIS, c'est le paramétrage SSL du site (certificats clients "Accepter" ou "Exiger") qui s'applique.
builder.WebHost.ConfigureKestrel(k => k.ConfigureHttpsDefaults(https =>
{
    https.ClientCertificateMode = ClientCertificateMode.AllowCertificate;
    https.AllowAnyClientCertificate();
}));

builder.Services.AddControllers(o => o.Filters.Add<ClientCertificateFilter>());

builder.Services.AddSingleton<WorkerRegistry>();
builder.Services.AddHttpClient<WorkerClient>();

builder.Services.AddEndpointsApiExplorer();
builder.Services.AddSwaggerGen(o =>
{
    o.SwaggerDoc("v1", new OpenApiInfo
    {
        Title = "PSOrchestra API",
        Version = "v1",
        Description = "Authentification par certificat client : le navigateur ou le client HTTP doit présenter " +
                      "un certificat dont l'empreinte est déclarée dans ClientCertificate:Thumbprints.",
    });

    var xml = Path.Combine(AppContext.BaseDirectory, "PSOController.API.xml");
    if (File.Exists(xml)) o.IncludeXmlComments(xml);
});

var app = builder.Build();

// Valide les sections "Workers" et "ClientCertificate" dès le démarrage plutôt qu'à la première requête
app.Services.GetRequiredService<WorkerRegistry>();
ClientCertificateFilter.ValidateAtStartup(app.Configuration);

app.UseSwagger();
app.UseSwaggerUI();

app.MapControllers();

app.Run();
