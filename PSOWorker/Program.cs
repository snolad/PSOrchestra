using System.Text.Json;
using Hangfire;
using Hangfire.Common;
using Hangfire.States;
using Microsoft.AspNetCore.Server.Kestrel.Https;
using Microsoft.Extensions.Options;
using PSOrchestra.Common.Security;
using PSOWorker.Scripts;
using PSOWorker.Security;
using PSOWorker.Vault;
using Serilog;

var builder = WebApplication.CreateBuilder(args);

// Logs : un fichier par jour dans <dossier de l'application>\logs, 30 jours conservés.
// Chemin basé sur ContentRootPath et non sur le dossier courant (sous IIS, c'est souvent inetsrv) :
// chaque sous-application IIS (un Worker par pool) écrit donc dans son propre dossier.
// shared: true car IIS peut faire tourner deux processus pendant un recyclage du pool.
Log.Logger = new LoggerConfiguration()
    .ReadFrom.Configuration(builder.Configuration)
    .WriteTo.Console()
    .WriteTo.File(Path.Combine(builder.Environment.ContentRootPath, "logs", "worker-.log"),
        rollingInterval: RollingInterval.Day, retainedFileCountLimit: 30, shared: true,
        outputTemplate: "{Timestamp:yyyy-MM-dd HH:mm:ss.fff} [{Level:u3}] {Message:lj}{NewLine}{Exception}")
    .CreateLogger();
builder.Services.AddSerilog();
// Trace aussi les erreurs de démarrage, sinon invisibles sous IIS
AppDomain.CurrentDomain.UnhandledException += (_, e) =>
{
    Log.Fatal(e.ExceptionObject as Exception, "Arrêt du Worker sur une erreur non gérée");
    Log.CloseAndFlush();
};

builder.Services.AddHangfire(cfg => cfg
    .UseSimpleAssemblyNameTypeSerializer()
    .UseRecommendedSerializerSettings()
    .UseInMemoryStorage());

// Deux groupes de workers :
//  - "reserved" ne traite que la file interactive : des places toujours libres pour les appels hybrides ;
//  - "general" traite la file interactive en priorité, puis la file default.
// Nombre maximal de scripts PowerShell simultanés = Reserved + General.
var workers = builder.Configuration.GetSection("Workers").Get<WorkersOptions>() ?? new();
builder.Services.AddHangfireServer(o =>
{
    o.ServerName = $"{Environment.MachineName}:reserved";
    o.WorkerCount = workers.Reserved;
    o.Queues = [WorkersOptions.InteractiveQueue];
});
builder.Services.AddHangfireServer(o =>
{
    o.ServerName = $"{Environment.MachineName}:general";
    o.WorkerCount = workers.General;
    o.Queues = [WorkersOptions.InteractiveQueue, WorkersOptions.DefaultQueue];
});

builder.Services.Configure<ScriptOptions>(builder.Configuration.GetSection("Scripts"));
builder.Services.AddTransient<ScriptRunner>();

// Secrets HashiCorp Vault (facultatif) : sans Vault:Url, rien n'est appelé et le Worker fonctionne normalement.
// Le certificat client n'est chargé qu'au premier appel : une erreur fait échouer les jobs concernés, pas le Worker.
builder.Services.Configure<VaultOptions>(builder.Configuration.GetSection(VaultOptions.Section));
builder.Services.AddSingleton<VaultClient>();
builder.Services.AddHttpClient(VaultClient.HttpClientName)
    .ConfigurePrimaryHttpMessageHandler(sp => VaultClient.CreateHandler(sp.GetRequiredService<IOptions<VaultOptions>>().Value));

// Authentification de l'API par certificat client (voir ApiAuthenticationMiddleware).
// En Kestrel direct : le certificat est demandé dès la connexion TLS, la chaîne n'est pas validée
// (c'est la liste d'empreintes qui fait foi). Sous IIS : netsh ... clientcertnegotiation=enable.
var apiValidator = ClientCertificateValidator.FromConfiguration(builder.Configuration);
builder.Services.AddSingleton(apiValidator);
builder.WebHost.ConfigureKestrel(k => k.ConfigureHttpsDefaults(https =>
{
    https.ClientCertificateMode = ClientCertificateMode.AllowCertificate;
    https.AllowAnyClientCertificate();
}));

var app = builder.Build();

// Une ligne par requête : méthode, chemin, code de retour, durée
app.UseSerilogRequestLogging();

if (apiValidator.IsEmpty)
    app.Logger.LogWarning("ClientCertificate:Thumbprints vide : seuls les appels locaux sont acceptés.");
else
    app.Logger.LogInformation("Authentification de l'API par certificat client activée.");

// État de Vault et cohérence de Scripts:Secrets : journalisé seulement, jamais bloquant
var vault = app.Services.GetRequiredService<VaultClient>();
vault.LogConfiguration();
foreach (var (script, secrets) in app.Services.GetRequiredService<IOptions<ScriptOptions>>().Value.Secrets)
{
    if (!vault.IsConfigured)
        app.Logger.LogWarning("Le script {Script} attend des secrets mais Vault n'est pas configuré : il échouera.", script);
    else
        foreach (var secret in secrets.Where(s => !vault.IsDeclared(s)))
            app.Logger.LogWarning("Le script {Script} attend le secret {Secret}, absent de Vault:Secrets.", script, secret);
}

// Toutes les routes sauf le tableau de bord Hangfire, qui a sa propre restriction (local uniquement)
app.UseWhen(ctx => !ctx.Request.Path.StartsWithSegments("/hangfire"),
    b => b.UseMiddleware<ApiAuthenticationMiddleware>());

// Tableau de bord Hangfire sur /hangfire.
// Par défaut, accessible uniquement en local (depuis le serveur lui-même).
app.UseHangfireDashboard("/hangfire");

app.MapGet("/", () => "Hello World!");

// Met un script en file d'attente.
//  - sans ?wait : file "default", réponse 202 immédiate avec l'id du job ;
//  - avec ?wait=N : file "interactive", attend jusqu'à N secondes la fin du script ;
//    200 avec le résultat s'il a fini à temps, sinon 202 (suivre avec GET /jobs/{id}).
// File pleine (Workers:MaxQueued) : 503 avec Retry-After, le script n'est pas mis en file.
var enqueueLock = new object();
app.MapPost("/scripts/{name}", async (string name, int? wait, StartScriptRequest? request,
    ScriptRunner runner, IBackgroundJobClient jobs, JobStorage storage, IConfiguration config,
    HttpContext http) =>
{
    if (runner.Resolve(name) is null)
        return Results.Problem($"Script '{name}' introuvable.", statusCode: 404);

    var version = request?.Version ?? config["Scripts:DefaultVersion"] ?? "7";
    if (!ScriptRunner.Versions.Contains(version))
        return Results.Problem($"Version '{version}' inconnue : utiliser \"7\" ou \"5.1\".", statusCode: 400);

    var parameters = request?.Parameters;
    var badParam = parameters?.Keys.FirstOrDefault(k => !ScriptRunner.IsValidParameterName(k));
    if (badParam is not null)
        return Results.Problem($"Nom de paramètre invalide : '{badParam}'.", statusCode: 400);

    if (wait is < 0 || wait > workers.MaxWaitSeconds)
        return Results.Problem($"wait doit être compris entre 0 et {workers.MaxWaitSeconds} secondes.", statusCode: 400);

    var queue = wait > 0 ? WorkersOptions.InteractiveQueue : WorkersOptions.DefaultQueue;
    string id;
    // Verrou : sans lui, des appels simultanés liraient le même compte et dépasseraient la limite
    lock (enqueueLock)
    {
        if (workers.MaxQueued > 0 && QueuedCount(storage) >= workers.MaxQueued)
        {
            app.Logger.LogWarning("Lancement de {Script} refusé : file pleine ({Max} jobs en attente).", name, workers.MaxQueued);
            http.Response.Headers.RetryAfter = WorkersOptions.RetryAfterSeconds.ToString();
            return Results.Problem($"File d'attente pleine ({workers.MaxQueued} jobs en attente) : réessayer plus tard.",
                statusCode: 503);
        }
        id = jobs.Enqueue<ScriptRunner>(queue, r => r.RunAsync(name, version, parameters, null));
    }

    if (wait > 0)
    {
        // Attente de la fin du job, sans bloquer de thread. Si le client se déconnecte,
        // on arrête d'attendre mais le script continue.
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(http.RequestAborted);
        cts.CancelAfter(TimeSpan.FromSeconds(wait.Value));
        try
        {
            while (true)
            {
                using (var conn = storage.GetConnection())
                {
                    if (IsFinal(conn.GetStateData(id)?.Name))
                        return Results.Ok(GetJobResult(storage, id));
                }
                await Task.Delay(250, cts.Token);
            }
        }
        catch (OperationCanceledException) { /* délai écoulé : on bascule en asynchrone */ }
    }

    return Results.Accepted($"/jobs/{id}", new { id, script = name, version, queue });
});

app.MapGet("/jobs/{id}", (string id, JobStorage storage) =>
    GetJobResult(storage, id) is { } result ? Results.Ok(result) : Results.NotFound());

app.Run();

// Jobs en attente dans les deux files, sans les scripts en cours d'exécution
static long QueuedCount(JobStorage storage)
{
    var monitor = storage.GetMonitoringApi();
    return monitor.EnqueuedCount(WorkersOptions.InteractiveQueue) + monitor.EnqueuedCount(WorkersOptions.DefaultQueue);
}

static bool IsFinal(string? state) =>
    state == SucceededState.StateName || state == FailedState.StateName || state == DeletedState.StateName;

static object? GetJobResult(JobStorage storage, string id)
{
    var d = storage.GetMonitoringApi().JobDetails(id);
    if (d is null) return null;

    var last = d.History.FirstOrDefault(); // l'historique est trié du plus récent au plus ancien
    using var conn = storage.GetConnection();
    var startedAt = SerializationHelper.Deserialize<DateTimeOffset?>(conn.GetJobParameter(id, "startedAt"));
    var finishedAt = SerializationHelper.Deserialize<DateTimeOffset?>(conn.GetJobParameter(id, "finishedAt"));

    var output = SerializationHelper.Deserialize<string?>(conn.GetJobParameter(id, "output"));

    return new
    {
        id,
        state = last?.StateName,
        startedAt,
        finishedAt,
        durationMs = (long?)(finishedAt - startedAt)?.TotalMilliseconds,
        exitCode = SerializationHelper.Deserialize<int?>(conn.GetJobParameter(id, "exitCode")),
        output,
        result = ParseResult(output),
        error = last?.StateName == FailedState.StateName && last.Data.TryGetValue("ExceptionMessage", out var msg) ? msg : null,
    };
}

// Sortie décodée si elle est entièrement un objet ou un tableau JSON, sinon null.
// MaxDepth sous la limite de 64 de System.Text.Json : "result" ajoute un niveau à la réponse, relue par l'API.
static JsonElement? ParseResult(string? output)
{
    if (output?.TrimStart() is not { Length: > 0 } text || text[0] is not ('{' or '[')) return null;
    try
    {
        using var doc = JsonDocument.Parse(text, new JsonDocumentOptions { MaxDepth = 60 });
        // Écriture à blanc : un emoji tronqué ("\ud83d" seul) passe l'analyse mais ferait échouer la réponse
        using (var writer = new Utf8JsonWriter(Stream.Null)) doc.RootElement.WriteTo(writer);
        return doc.RootElement.Clone();
    }
    catch (Exception ex) when (ex is JsonException or InvalidOperationException)
    {
        return null;
    }
}
