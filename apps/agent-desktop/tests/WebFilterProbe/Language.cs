using System.Globalization;

/// <summary>
/// Only for run-windows-lock-screen.ps1 on a disposable runner. Windows takes another display language only when it is
/// installed and the person signs in again. So the test names this library in OSRA.runtimeconfig.json, which only an
/// administrator can change, and .NET runs it before the program. The language stands in a file beside it. The words, their
/// direction and the libraries they come from are then the real ones.
/// It also writes down what the lock page says aloud, and lets the sound go to memory: the runner has no loudspeaker.
/// </summary>
internal class StartupHook
{
    public static void Initialize()
    {
        var folder = Path.GetDirectoryName(typeof(StartupHook).Assembly.Location)!;
        var language = CultureInfo.GetCultureInfo(File.ReadAllText(Path.Combine(folder, "language.txt")).Trim());
        CultureInfo.DefaultThreadCurrentUICulture = language;
        CultureInfo.CurrentUICulture = language;
        Listen();
    }

    private static void Listen()
    {
        var file = $@"C:\Windows\Temp\osra-said-{Environment.ProcessId}.txt";
        dynamic? sound = null;
        FamilyShield.Agent.Services.PageVoice.Output = () => sound = Activator.CreateInstance(Type.GetTypeFromProgID("SAPI.SpMemoryStream", true)!);
        FamilyShield.Agent.Services.PageVoice.Said += words =>
        {
            // On the page's own thread, like the voice. The number is the sound so far, before these words.
            var bytes = ((byte[]?)sound?.GetData())?.Length ?? 0;
            File.AppendAllText(file, $"{bytes}|{words}{Environment.NewLine}");
        };
    }
}
