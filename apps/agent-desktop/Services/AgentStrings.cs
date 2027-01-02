using System.Globalization;
using System.Net;
using System.Resources;
using System.Windows.Forms;

namespace FamilyShield.Agent.Services;

/// <summary>
/// #1148: 7-language resource loader for the Windows desktop agent (<c>en</c>, <c>ar</c>,
/// <c>tr</c>, <c>ur</c>, <c>id</c>, <c>ms</c>, <c>fr</c>). Numeric placeholders always format
/// with <see cref="CultureInfo.InvariantCulture"/> so Western digits (R9) are preserved in every
/// locale including Arabic and Urdu.
/// </summary>
internal static class AgentStrings
{
    internal static readonly string[] SupportedLanguages = ["en", "ar", "tr", "ur", "id", "ms", "fr"];

    private static readonly ResourceManager Manager =
        new("FamilyShield.Agent.Resources.AgentStrings", typeof(AgentStrings).Assembly);

    internal static CultureInfo EffectiveCulture(CultureInfo? culture = null) =>
        culture ?? CultureInfo.CurrentUICulture;

    /// <summary>
    /// True iff the resolved UI catalog is one of our shipped RTL languages (<c>ar</c> or <c>ur</c>).
    /// Unsupported RTL OS locales (e.g. <c>he-IL</c>, <c>fa-IR</c>) fall back to English copy and
    /// therefore must stay LTR rather than mirroring English UI controls.
    /// </summary>
    internal static bool IsRtl(CultureInfo? culture = null)
    {
        var c = EffectiveCulture(culture);
        return c.TwoLetterISOLanguageName is "ar" or "ur";
    }

    internal static string Get(string key, CultureInfo? culture = null)
    {
        var value = Manager.GetString(key, EffectiveCulture(culture));
        if (string.IsNullOrEmpty(value))
            throw new InvalidOperationException($"Missing AgentStrings resource '{key}'.");
        return value;
    }

    internal static string Format(string key, params object[] args) =>
        Format(key, culture: null, args);

    internal static string Format(string key, CultureInfo? culture, params object[] args) =>
        string.Format(CultureInfo.InvariantCulture, Get(key, culture), args);

    internal static void ApplyFormDirection(Form form, CultureInfo? culture = null)
    {
        if (!IsRtl(culture)) return;
        form.RightToLeft = RightToLeft.Yes;
        form.RightToLeftLayout = true;
    }

    internal static string BuildBlockPageHtml(CultureInfo? culture = null)
    {
        var c = EffectiveCulture(culture);
        var lang = SupportedLanguages.Contains(c.TwoLetterISOLanguageName, StringComparer.OrdinalIgnoreCase)
            ? c.TwoLetterISOLanguageName.ToLowerInvariant()
            : "en";
        var dir = IsRtl(c) ? "rtl" : "ltr";
        var heading = WebUtility.HtmlEncode(Get("WebFilterBlockedHeading", c));
        return $"<!doctype html><html lang=\"{lang}\" dir=\"{dir}\"><head><meta charset=\"utf-8\"><title>{heading}</title></head><body><h1>{heading}</h1></body></html>";
    }

    // Strongly-named accessors for the user-visible desktop UI strings.
    internal static string AppName(CultureInfo? c = null) => Get("AppName", c);
    internal static string PairingTitle(CultureInfo? c = null) => Get("PairingTitle", c);
    internal static string PairingCodeLabel(CultureInfo? c = null) => Get("PairingCodeLabel", c);
    internal static string PairingPinLabel(CultureInfo? c = null) => Get("PairingPinLabel", c);
    internal static string PairingPinRepeatLabel(CultureInfo? c = null) => Get("PairingPinRepeatLabel", c);
    internal static string PairingButtonPair(CultureInfo? c = null) => Get("PairingButtonPair", c);
    internal static string PairingButtonCancel(CultureInfo? c = null) => Get("PairingButtonCancel", c);
    internal static string PairingErrorCodeEmpty(CultureInfo? c = null) => Get("PairingErrorCodeEmpty", c);
    internal static string PairingErrorPinInvalid(int minLength, int maxLength, CultureInfo? c = null) =>
        Format("PairingErrorPinInvalid", c, minLength, maxLength);
    internal static string PairingErrorPinMismatch(CultureInfo? c = null) => Get("PairingErrorPinMismatch", c);
    internal static string PairingStatusPairing(CultureInfo? c = null) => Get("PairingStatusPairing", c);
    internal static string PairingStatusWaiting(CultureInfo? c = null) => Get("PairingStatusWaiting", c);
    internal static string PairingErrorRejected(CultureInfo? c = null) => Get("PairingErrorRejected", c);
    internal static string PairingErrorFailed(string detail, CultureInfo? c = null)
    {
        var isolated = IsRtl(c) ? $"\u2068{detail}\u2069" : detail;
        return Format("PairingErrorFailed", c, isolated);
    }
    internal static string PairingRefusedCodeInUse(CultureInfo? c = null) => Get("PairingRefusedCodeInUse", c);
    internal static string PairingRefusedConsentRequired(CultureInfo? c = null) => Get("PairingRefusedConsentRequired", c);
    internal static string PairingRefusedDeclined(CultureInfo? c = null) => Get("PairingRefusedDeclined", c);
    internal static string PairingRefusedExpired(CultureInfo? c = null) => Get("PairingRefusedExpired", c);
    internal static string PinCannotCheck(CultureInfo? c = null) => Get("PinCannotCheck", c);
    /// <summary>Four forms, because Arabic counts one, two, three to ten, and more in different words.</summary>
    internal static string PinWait(int minutes, CultureInfo? c = null) => minutes switch
    {
        1 => Get("PinWaitOne", c),
        2 => Get("PinWaitTwo", c),
        >= 3 and <= 10 => Format("PinWaitFew", c, minutes),
        _ => Format("PinWaitMany", c, minutes),
    };
    internal static string ServiceNotAnswering(CultureInfo? c = null) => Get("ServiceNotAnswering", c);
    internal static string PinTypeAgain(CultureInfo? c = null) => Get("PinTypeAgain", c);
    internal static string PinWrong(CultureInfo? c = null) => Get("PinWrong", c);
    internal static string ReadAloud(CultureInfo? c = null) => Get("ReadAloud", c);
    internal static string NoVoice(CultureInfo? c = null) => Get("NoVoice", c);
    internal static string DigitEntered(CultureInfo? c = null) => Get("DigitEntered", c);
    internal static string DigitDeleted(CultureInfo? c = null) => Get("DigitDeleted", c);
    internal static string Accessibility(CultureInfo? c = null) => Get("Accessibility", c);
    internal static string AidNarrator(CultureInfo? c = null) => Get("AidNarrator", c);
    internal static string AidMagnifier(CultureInfo? c = null) => Get("AidMagnifier", c);
    internal static string AidKeyboard(CultureInfo? c = null) => Get("AidKeyboard", c);
    internal static string PinOpenTitle(CultureInfo? c = null) => Get("PinOpenTitle", c);
    internal static string PinOpenNote(CultureInfo? c = null) => Get("PinOpenNote", c);
    internal static string PinOpen15Minutes(CultureInfo? c = null) => Get("PinOpen15Minutes", c);
    internal static string PinOpen1Hour(CultureInfo? c = null) => Get("PinOpen1Hour", c);
    internal static string PinOpenUntilLocked(CultureInfo? c = null) => Get("PinOpenUntilLocked", c);
    internal static string OverlayUnlockButton(CultureInfo? c = null) => Get("OverlayUnlockButton", c);
    internal static string OverlayLockedTitle(CultureInfo? c = null) => Get("OverlayLockedTitle", c);
    internal static string OverlayLockedMessage(CultureInfo? c = null) => Get("OverlayLockedMessage", c);
    internal static string OverlayPausedTitle(CultureInfo? c = null) => Get("OverlayPausedTitle", c);
    internal static string OverlayPausedMessage(CultureInfo? c = null) => Get("OverlayPausedMessage", c);
    internal static string OverlayWindDownMessage(CultureInfo? c = null) => Get("OverlayWindDownMessage", c);
    internal static string OverlayBedtimeMessage(CultureInfo? c = null) => Get("OverlayBedtimeMessage", c);
    internal static string OverlayScreenTimeMessage(CultureInfo? c = null) => Get("OverlayScreenTimeMessage", c);
    internal static string SosToastTitle(CultureInfo? c = null) => Get("SosToastTitle", c);
    internal static string SosToastOk(CultureInfo? c = null) => Get("SosToastOk", c);
    internal static string SosFeedbackSent(CultureInfo? c = null) => Get("SosFeedbackSent", c);
    internal static string SosFeedbackFailed(CultureInfo? c = null) => Get("SosFeedbackFailed", c);
    internal static string SosFeedbackSending(CultureInfo? c = null) => Get("SosFeedbackSending", c);
    internal static string WebFilterBlockedHeading(CultureInfo? c = null) => Get("WebFilterBlockedHeading", c);
    internal static string ChildAccountTitle(CultureInfo? c = null) => Get("ChildAccountTitle", c);
    internal static string ChildAccountIntro(CultureInfo? c = null) => Get("ChildAccountIntro", c);
    internal static string ChildAccountAdminNote(CultureInfo? c = null) => Get("ChildAccountAdminNote", c);
    internal static string ChildAccountNoAccountHint(CultureInfo? c = null) => Get("ChildAccountNoAccountHint", c);
    internal static string ChildAccountContinue(CultureInfo? c = null) => Get("ChildAccountContinue", c);
}
