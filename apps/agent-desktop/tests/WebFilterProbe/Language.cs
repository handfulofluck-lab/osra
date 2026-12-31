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

    private static readonly string Said = $@"C:\Windows\Temp\osra-said-{Environment.ProcessId}.txt";

    /// <summary>"screen said": an older program with this number has said something. 0 when nothing of it is left.</summary>
    internal static int OldWordsAreGone()
    {
        File.WriteAllText(Said, "0|old words");
        Listen();
        return File.ReadAllText(Said).Length == 0 ? 0 : 1;
    }

    private static void Listen()
    {
        // Windows gives the number of a program that has ended to a new one.
        File.WriteAllText(Said, "");
        dynamic? sound = null;
        FamilyShield.Agent.Services.PageVoice.Output = () => sound = Activator.CreateInstance(Type.GetTypeFromProgID("SAPI.SpMemoryStream", true)!);
        FamilyShield.Agent.Services.PageVoice.Said += words =>
        {
            // On the page's own thread, like the voice. The number is the sound so far, before these words.
            var bytes = ((byte[]?)sound?.GetData())?.Length ?? 0;
            File.AppendAllText(Said, $"{bytes}|{words}{Environment.NewLine}");
        };
    }
}
