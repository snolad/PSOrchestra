var builder = WebApplication.CreateBuilder(args);
var app = builder.Build();

app.MapGet("/", () => "Hello World!");

app.MapGet("/jobs/{id}", (string id) =>
{
    var d = JobStorage.Current.GetMonitoringApi().JobDetails(id);
    return d is null ? Results.NotFound()
        : Results.Ok(new { id, state = d.History.FirstOrDefault()?.StateName });
});

app.Run();
