using Microsoft.AspNetCore.Server.Kestrel.Https;
using Microsoft.OpenApi.Models;
using PSOController.API.Filters;
using PSOController.API.Services;
using PSOrchestra.Common.Security;
using Serilog;

var builder = WebApplication.CreateBuilder(args);

// Logs : un fichier par jour dans <dossier de l'application>\logs, 30 jours conservés.
// Chemin basé sur ContentRootPath et non sur le dossier courant (sous IIS, c'est souvent inetsrv).
// shared: true car IIS peut faire tourner deux processus pendant un recyclage du pool.
Log.Logger = new LoggerConfiguration()
    .ReadFrom.Configuration(builder.Configuration)
    .WriteTo.Console()
    .WriteTo.File(Path.Combine(builder.Environment.ContentRootPath, "logs", "api-.log"),
        rollingInterval: RollingInterval.Day, retainedFileCountLimit: 30, shared: true,
        outputTemplate: "{Timestamp:yyyy-MM-dd HH:mm:ss.fff} [{Level:u3}] {Message:lj}{NewLine}{Exception}")
    .CreateLogger();
builder.Services.AddSerilog();
// Trace aussi les erreurs de démarrage (configuration manquante…), sinon invisibles sous IIS
AppDomain.CurrentDomain.UnhandledException += (_, e) =>
{
    Log.Fatal(e.ExceptionObject as Exception, "Arrêt de l'API sur une erreur non gérée");
    Log.CloseAndFlush();
};

// Hébergement Kestrel direct : demande un certificat client sur les endpoints HTTPS.
// La chaîne n'est pas validée ici : l'autorisation repose sur la liste d'empreintes (ClientCertificateFilter).
// Sous IIS, c'est le paramétrage SSL du site (certificats clients "Accepter" ou "Exiger") qui s'applique.
builder.WebHost.ConfigureKestrel(k => k.ConfigureHttpsDefaults(https =>
{
    https.ClientCertificateMode = ClientCertificateMode.AllowCertificate;
    https.AllowAnyClientCertificate();
}));

builder.Services.AddSingleton(ClientCertificateValidator.FromConfiguration(builder.Configuration));
builder.Services.AddControllers(o => o.Filters.Add<ClientCertificateFilter>());

// Singleton : les compteurs doivent survivre d'une requête à l'autre
builder.Services.AddSingleton<LaunchRateLimitFilter>();

builder.Services.AddSingleton<WorkerRegistry>();
builder.Services.AddSingleton<WorkerClientCertificate>();
builder.Services.AddHttpContextAccessor();

// Appels API → Workers : certificat client de l'API (mTLS) et validation du certificat serveur
// de chaque Worker (empreinte épinglée, ou validation Windows standard).
builder.Services.AddHttpClient<WorkerClient>()
    .ConfigurePrimaryHttpMessageHandler(sp =>
    {
        var registry = sp.GetRequiredService<WorkerRegistry>();
        var handler = new HttpClientHandler
        {
            ClientCertificateOptions = ClientCertificateOption.Manual,
            ServerCertificateCustomValidationCallback = registry.ValidateServerCertificate,
        };
        if (sp.GetRequiredService<WorkerClientCertificate>().Certificate is { } cert)
            handler.ClientCertificates.Add(cert);
        return handler;
    });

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

// Une ligne par requête : méthode, chemin, code de retour, durée
app.UseSerilogRequestLogging();

// Valide les sections "Workers", "WorkerAuth" et "ClientCertificate" dès le démarrage plutôt qu'à la première requête
app.Services.GetRequiredService<WorkerRegistry>();
app.Services.GetRequiredService<WorkerClientCertificate>();
ClientCertificateFilter.ValidateAtStartup(app.Services.GetRequiredService<ClientCertificateValidator>());

app.UseSwagger();
app.UseSwaggerUI();

app.MapControllers();

app.Run();
