using Hangfire;
using Hangfire.Common;
using Hangfire.States;
using PSOWorker.Scripts;

var builder = WebApplication.CreateBuilder(args);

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

var app = builder.Build();

// Tableau de bord Hangfire sur /hangfire.
// Par défaut, accessible uniquement en local (depuis le serveur lui-même).
app.UseHangfireDashboard("/hangfire");

app.MapGet("/", () => "Hello World!");

// Met un script en file d'attente.
//  - sans ?wait : file "default", réponse 202 immédiate avec l'id du job ;
//  - avec ?wait=N : file "interactive", attend jusqu'à N secondes la fin du script ;
//    200 avec le résultat s'il a fini à temps, sinon 202 (suivre avec GET /jobs/{id}).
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
    var id = jobs.Enqueue<ScriptRunner>(queue, r => r.RunAsync(name, version, parameters, null));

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

static bool IsFinal(string? state) =>
    state == SucceededState.StateName || state == FailedState.StateName || state == DeletedState.StateName;

static object? GetJobResult(JobStorage storage, string id)
{
    var d = storage.GetMonitoringApi().JobDetails(id);
    if (d is null) return null;

    var last = d.History.FirstOrDefault(); // l'historique est trié du plus récent au plus ancien
    using var conn = storage.GetConnection();

    return new
    {
        id,
        state = last?.StateName,
        exitCode = SerializationHelper.Deserialize<int?>(conn.GetJobParameter(id, "exitCode")),
        output = SerializationHelper.Deserialize<string?>(conn.GetJobParameter(id, "output")),
        error = last?.StateName == FailedState.StateName && last.Data.TryGetValue("ExceptionMessage", out var msg) ? msg : null,
    };
}
