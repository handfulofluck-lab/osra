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

    /// <summary>Windows gives the number of a program that has ended to a new one, so an older file of the same number is emptied.</summary>
    private static string FreshFile()
    {
        var file = $@"C:\Windows\Temp\osra-said-{Environment.ProcessId}.txt";
        File.WriteAllText(file, "");
        return file;
    }

    /// <summary>"screen said": an older program with this number has said something. 0 when nothing of it is left.</summary>
    internal static int OldWordsAreGone()
    {
        File.WriteAllText($@"C:\Windows\Temp\osra-said-{Environment.ProcessId}.txt", "0|old words");
        return File.ReadAllText(FreshFile()).Length == 0 ? 0 : 1;
    }

    private static void Listen()
    {
        var file = FreshFile();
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
