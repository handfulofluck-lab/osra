using System.Globalization;

namespace FamilyShield.Agent.Services;

/// <summary>
/// The lock page's own voice, for a computer on which Windows doesn't let Narrator come to it. It speaks with a voice of the
/// page's language or not at all: a wrong one would read words that nobody understands. It never gets a digit of the PIN.
/// Windows' own speech ("SAPI") makes the sound, in this program, so it works with the page's few rights.
/// </summary>
internal sealed class PageVoice
{
    // Voices of the classic kind, then those that Windows' own settings install.
    private static readonly string[] Places =
    [
        @"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Speech\Voices",
        @"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Speech_OneCore\Voices",
    ];

    // Windows' own numbers for its speech. A name would first be looked up, and this page takes nothing by a name.
    private static readonly Guid VoiceList = new("A910187F-0C7A-45AC-92CC-59EDAFB77B53");
    private static readonly Guid Voice = new("96749377-3391-11D2-9EE3-00C04F797396");

    private const int Later = 1, InsteadOfTheRest = 2, PlainWords = 16;
    private const int Speaking = 2;

    private readonly dynamic _voice;
    private bool _important;

    /// <summary>Everything that was said, for the tests: a machine of theirs has no loudspeaker.</summary>
    internal static event Action<string>? Said;

    /// <summary>Where the sound goes, for the tests. Null: to the loudspeaker.</summary>
    internal static Func<object?> Output = () => null;

    private PageVoice(dynamic voice) => _voice = voice;

    /// <summary>Null when this computer has no voice for the language of the page.</summary>
    public static PageVoice? Find(CultureInfo culture)
    {
        var language = LanguageOf(culture);
        foreach (var place in Places)
        {
            try
            {
                dynamic category = New(VoiceList);
                category.SetId(place, false);
                var all = category.EnumerateTokens("", "");
                for (var i = 0; i < (int)all.Count; i++)
                {
                    var one = all.Item(i);
                    try
                    {
                        if (!Speaks((string)one.GetAttribute("Language"), language)) continue;
                        dynamic voice = New(Voice);
                        // Here Windows loads what makes the sound. A voice of another company may be refused; then the next one.
                        voice.Voice = one;
                        if (Output() is { } output) voice.AudioOutputStream = output;
                        return new PageVoice(voice);
                    }
                    catch (Exception)
                    {
                        // Not this one.
                    }
                }
            }
            catch (Exception)
            {
                // This place isn't there on this computer.
            }
        }
        return null;
    }

    /// <summary>The page's words are English where OSRA doesn't have the language of Windows.</summary>
    internal static string LanguageOf(CultureInfo culture) =>
        AgentStrings.SupportedLanguages.Contains(culture.TwoLetterISOLanguageName) ? culture.TwoLetterISOLanguageName : "en";

    /// <summary>Windows writes a voice's languages as numbers in base 16, such as "409;9".</summary>
    internal static bool Speaks(string languages, string language) =>
        languages.Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).Any(number =>
        {
            if (!int.TryParse(number, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var id)) return false;
            try
            {
                return CultureInfo.GetCultureInfo(id).TwoLetterISOLanguageName == language;
            }
            catch (ArgumentException)
            {
                return false; // a language that this Windows doesn't know
            }
        });

    /// <summary>
    /// What is new replaces what is still being said. Only an important sentence, such as the answer to an SOS, is said to its
    /// end: the part of the page that somebody goes to meanwhile, or a digit, comes after it.
    /// </summary>
    public void Say(string words, bool important)
    {
        try
        {
            var waits = !important && _important && (int)_voice.Status.RunningState == Speaking;
            _voice.Speak(words, Later | PlainWords | (waits ? 0 : InsteadOfTheRest));
            if (!waits) _important = important;
            Said?.Invoke(words);
        }
        catch (Exception)
        {
            // No loudspeaker at this moment. The words are on the page.
        }
    }

    public void Stop()
    {
        try
        {
            _voice.Speak("", Later | InsteadOfTheRest);
        }
        catch (Exception)
        {
            // It is silent already.
        }
    }

    private static object New(Guid number) => Activator.CreateInstance(Type.GetTypeFromCLSID(number, throwOnError: true)!)!;
}
