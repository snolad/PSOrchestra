using Hangfire;
using Hangfire.Common;
using PsJobs.Worker.Scripts;

var builder = WebApplication.CreateBuilder(args);

builder.Services.AddHangfire(cfg => cfg
    .UseSimpleAssemblyNameTypeSerializer()
    .UseRecommendedSerializerSettings()
    .UseInMemoryStorage());
builder.Services.AddHangfireServer();

builder.Services.Configure<ScriptOptions>(builder.Configuration.GetSection("Scripts"));
builder.Services.AddTransient<ScriptRunner>();

var app = builder.Build();

// Tableau de bord Hangfire sur /hangfire.
// Par défaut, accessible uniquement en local (depuis le serveur lui-même).
app.UseHangfireDashboard("/hangfire");

app.MapGet("/", () => "Hello World!");

// Met un script en file d'attente et renvoie l'id du job sans attendre la fin du script.
app.MapPost("/scripts/{name}", (string name, StartScriptRequest? request,
    ScriptRunner runner, IBackgroundJobClient jobs, IConfiguration config) =>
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

    var id = jobs.Enqueue<ScriptRunner>(r => r.RunAsync(name, version, parameters, null));
    return Results.Accepted($"/jobs/{id}", new { id, script = name, version });
});

app.MapGet("/jobs/{id}", (string id, JobStorage storage) =>
{
    var d = storage.GetMonitoringApi().JobDetails(id);
    if (d is null) return Results.NotFound();

    var last = d.History.FirstOrDefault(); // l'historique est trié du plus récent au plus ancien
    using var conn = storage.GetConnection();
    var exitCode = SerializationHelper.Deserialize<int?>(conn.GetJobParameter(id, "exitCode"));

    return Results.Ok(new
    {
        id,
        state = last?.StateName,
        exitCode,
        output = SerializationHelper.Deserialize<string?>(conn.GetJobParameter(id, "output")),
        error = last?.StateName == "Failed" && last.Data.TryGetValue("ExceptionMessage", out var msg) ? msg : null,
    });
});

app.Run();
