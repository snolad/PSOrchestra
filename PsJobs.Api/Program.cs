var builder = WebApplication.CreateBuilder(args);
builder.Services.AddHttpClient("worker",
    c => c.BaseAddress = new Uri(builder.Configuration["WorkerUrl"]!));
var app = builder.Build();

var apiKey = builder.Configuration["ApiKey"]!;
var api = app.MapGroup("/").AddEndpointFilter(async (ctx, next) =>
    ctx.HttpContext.Request.Headers["X-Api-Key"] == apiKey
        ? await next(ctx) : Results.Unauthorized());

api.MapPost("/scripts/{name}", (string name, IHttpClientFactory f) =>
    Relay(f, c => c.PostAsync($"scripts/{Uri.EscapeDataString(name)}", null)));

api.MapGet("/jobs/{id}", (string id, IHttpClientFactory f) =>
    Relay(f, c => c.GetAsync($"jobs/{Uri.EscapeDataString(id)}")));

app.Run();

static async Task<IResult> Relay(IHttpClientFactory f,
    Func<HttpClient, Task<HttpResponseMessage>> call)
{
    try
    {
        var r = await call(f.CreateClient("worker"));
        return Results.Content(await r.Content.ReadAsStringAsync(),
            "application/json", statusCode: (int)r.StatusCode);
    }
    catch (HttpRequestException)
    {
        return Results.Problem("Worker injoignable", statusCode: 503);
    }
}