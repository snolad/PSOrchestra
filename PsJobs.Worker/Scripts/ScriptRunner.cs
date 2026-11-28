using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;
using Hangfire;
using Hangfire.Server;
using Microsoft.Extensions.Options;

namespace PsJobs.Worker.Scripts;

/// <summary>Résout les scripts autorisés et les exécute avec PowerShell 5.1 ou 7.</summary>
public partial class ScriptRunner(IOptions<ScriptOptions> options, IHostEnvironment env, ILogger<ScriptRunner> logger)
{
    public static readonly string[] Versions = ["7", "5.1"];

    private readonly ScriptOptions _opt = options.Value;

    // Nom de script : lettres, chiffres, '-', '_' uniquement (pas de chemin, pas d'extension).
    [GeneratedRegex("^[A-Za-z0-9_-]+$")]
    private static partial Regex ScriptNameRegex();

    // Nom de paramètre PowerShell valide.
    [GeneratedRegex("^[A-Za-z_][A-Za-z0-9_]*$")]
    private static partial Regex ParamNameRegex();

    public static bool IsValidParameterName(string name) => ParamNameRegex().IsMatch(name);

    /// <summary>Renvoie le chemin complet du script s'il existe dans le dossier autorisé, sinon null.</summary>
    public string? Resolve(string name)
    {
        if (!ScriptNameRegex().IsMatch(name)) return null;

        var dir = System.IO.Path.GetFullPath(_opt.Path, env.ContentRootPath);
        var path = System.IO.Path.Combine(dir, name + ".ps1");
        return File.Exists(path) ? path : null;
    }

    /// <summary>Exécuté par Hangfire. Une exception fait passer le job en Failed ; pas de relance automatique.</summary>
    [AutomaticRetry(Attempts = 0)]
    [DisplayName("Script {0} (PowerShell {1})")]
    public async Task RunAsync(string name, string version, Dictionary<string, string>? parameters,
        PerformContext? context)
    {
        var path = Resolve(name)
            ?? throw new FileNotFoundException($"Script '{name}' introuvable dans {_opt.Path}.");

        var psi = new ProcessStartInfo(version == "5.1" ? _opt.Pwsh51 : _opt.Pwsh7)
        {
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true,
            // PowerShell (5.1 comme 7) écrit dans la page de code OEM quand sa sortie est redirigée
            StandardOutputEncoding = OemEncoding,
            StandardErrorEncoding = OemEncoding,
            WorkingDirectory = System.IO.Path.GetDirectoryName(path)!,
        };
        foreach (var a in new[] { "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", path })
            psi.ArgumentList.Add(a);
        foreach (var (key, value) in parameters ?? [])
        {
            // Vérifié à la création du job, revérifié ici par sécurité
            if (!IsValidParameterName(key)) throw new ArgumentException($"Nom de paramètre invalide : '{key}'.");
            psi.ArgumentList.Add("-" + key);
            psi.ArgumentList.Add(value);
        }

        var output = new StringBuilder();
        var sync = new object();
        void Append(string? line, bool isError)
        {
            if (line is null) return;
            lock (sync) output.AppendLine(isError ? "[ERR] " + line : line);
        }

        logger.LogInformation("Lancement de {Script} avec PowerShell {Version}", path, version);

        using var process = new Process { StartInfo = psi };
        process.OutputDataReceived += (_, e) => Append(e.Data, false);
        process.ErrorDataReceived += (_, e) => Append(e.Data, true);
        process.Start();
        process.BeginOutputReadLine();
        process.BeginErrorReadLine();

        using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(_opt.TimeoutMinutes));
        var timedOut = false;
        try
        {
            await process.WaitForExitAsync(timeout.Token);
        }
        catch (OperationCanceledException)
        {
            timedOut = true;
            process.Kill(entireProcessTree: true);
            await process.WaitForExitAsync();
        }

        string text;
        lock (sync) text = output.ToString();

        context?.SetJobParameter("output", text);
        context?.SetJobParameter("exitCode", timedOut ? null : process.ExitCode);

        if (timedOut)
            throw new TimeoutException($"Script '{name}' arrêté après {_opt.TimeoutMinutes} min.");
        if (process.ExitCode != 0)
            throw new ScriptFailedException(name, process.ExitCode);
    }

    private static readonly Encoding OemEncoding = CreateOemEncoding();

    private static Encoding CreateOemEncoding()
    {
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
        return Encoding.GetEncoding(CultureInfo.CurrentCulture.TextInfo.OEMCodePage);
    }
}

public class ScriptFailedException(string name, int exitCode)
    : Exception($"Le script '{name}' s'est terminé avec le code {exitCode}.");
