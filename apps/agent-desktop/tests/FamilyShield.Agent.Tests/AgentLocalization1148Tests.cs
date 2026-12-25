using System.Globalization;
using System.Text.RegularExpressions;
using System.Windows.Forms;
using System.Xml.Linq;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #1148: 7-language localization parity, satellite assembly loading, R9 Western-digit guard,
/// RTL directionality, UTF-8 block-page HTML, and no-hardcoded-UI-string source gate for the
/// Windows desktop agent.
/// </summary>
public sealed class AgentLocalization1148Tests
{
    private static readonly Regex NonWesternDigits = new(@"[\u0660-\u0669\u06F0-\u06F9]", RegexOptions.Compiled);
    private static readonly Regex ArabicScript = new(@"[\u0600-\u06FF]", RegexOptions.Compiled);
    private static readonly Regex Placeholder = new(@"\{[0-9]+\}", RegexOptions.Compiled);

    private static string LocateDesktopRoot()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null)
        {
            if (File.Exists(Path.Combine(dir.FullName, "FamilyShield.Agent.csproj")))
                return dir.FullName;
            var candidate = Path.Combine(dir.FullName, "apps", "agent-desktop");
            if (File.Exists(Path.Combine(candidate, "FamilyShield.Agent.csproj")))
                return candidate;
            dir = dir.Parent;
        }
        throw new DirectoryNotFoundException("Could not locate apps/agent-desktop from AppContext.BaseDirectory.");
    }

    private static Dictionary<string, string> ReadResx(string path)
    {
        var doc = XDocument.Load(path);
        return doc.Root!
            .Elements("data")
            .ToDictionary(
                el => el.Attribute("name")!.Value,
                el => el.Element("value")!.Value,
                StringComparer.Ordinal);
    }

    // Mutant: delete a key from any .resx file, typo a {0} placeholder, or put Arabic-Indic digits into a .resx.
    [Fact]
    public void AllSevenResxCatalogsHaveExactParityValidPlaceholdersAndWesternDigits()
    {
        var resDir = Path.Combine(LocateDesktopRoot(), "Resources");
        var en = ReadResx(Path.Combine(resDir, "AgentStrings.resx"));
        Assert.Equal(37, en.Count);

        foreach (var (key, value) in en)
        {
            Assert.False(string.IsNullOrWhiteSpace(value), $"en.{key} is empty");
            Assert.DoesNotMatch(ArabicScript, value);
        }

        foreach (var lang in AgentStrings.SupportedLanguages)
        {
            var fileName = lang == "en" ? "AgentStrings.resx" : $"AgentStrings.{lang}.resx";
            var path = Path.Combine(resDir, fileName);
            Assert.True(File.Exists(path), $"Missing {fileName}");
            var catalog = ReadResx(path);

            Assert.Equal(en.Keys.OrderBy(k => k), catalog.Keys.OrderBy(k => k));
            foreach (var key in en.Keys)
            {
                var value = catalog[key];
                Assert.False(string.IsNullOrWhiteSpace(value), $"{lang}.{key} is empty");
                Assert.DoesNotMatch(NonWesternDigits, value);
                var expectedPh = Placeholder.Matches(en[key]).Select(m => m.Value).OrderBy(v => v).ToArray();
                var actualPh = Placeholder.Matches(value).Select(m => m.Value).OrderBy(v => v).ToArray();
                Assert.Equal(expectedPh, actualPh);
            }
        }
    }

    // Mutant: break ResourceManager base name or omit satellite assemblies so non-EN cultures silently fall back to EN.
    [Theory]
    [InlineData("en", "en-US", false)]
    [InlineData("ar", "ar-EG", true)]
    [InlineData("tr", "tr-TR", false)]
    [InlineData("ur", "ur-PK", true)]
    [InlineData("id", "id-ID", false)]
    [InlineData("ms", "ms-MY", false)]
    [InlineData("fr", "fr-CA", false)]
    public void RuntimeResourceManagerLoadsDistinctLocalizedStringsAndRtlMetadata(
        string lang, string regionalTag, bool expectedRtl)
    {
        var baseCulture = new CultureInfo(lang);
        var regionalCulture = new CultureInfo(regionalTag);

        Assert.Equal(expectedRtl, AgentStrings.IsRtl(baseCulture));
        Assert.Equal(expectedRtl, AgentStrings.IsRtl(regionalCulture));

        var enKeys = ReadResx(Path.Combine(LocateDesktopRoot(), "Resources", "AgentStrings.resx")).Keys;
        foreach (var key in enKeys)
        {
            var val = AgentStrings.Get(key, regionalCulture);
            Assert.False(string.IsNullOrWhiteSpace(val), $"{regionalTag}.{key} empty");
            Assert.DoesNotMatch(NonWesternDigits, val);
        }

        if (lang != "en")
        {
            var enCulture = new CultureInfo("en");
            Assert.NotEqual(AgentStrings.PairingTitle(enCulture), AgentStrings.PairingTitle(regionalCulture));
            Assert.NotEqual(AgentStrings.OverlayUnlockButton(enCulture), AgentStrings.OverlayUnlockButton(regionalCulture));
            Assert.NotEqual(AgentStrings.OverlayBedtimeMessage(enCulture), AgentStrings.OverlayBedtimeMessage(regionalCulture));
            Assert.NotEqual(AgentStrings.SosFeedbackSent(enCulture), AgentStrings.SosFeedbackSent(regionalCulture));
            Assert.NotEqual(AgentStrings.WebFilterBlockedHeading(enCulture), AgentStrings.WebFilterBlockedHeading(regionalCulture));
            Assert.NotEqual(AgentStrings.PairingRefusedDeclined(enCulture), AgentStrings.PairingRefusedDeclined(regionalCulture));
        }

        // R9 Western digits on interpolated ints even under ar-EG / ur-PK.
        var pinMsg = AgentStrings.PairingErrorPinInvalid(ParentPinPolicy.MinLength, ParentPinPolicy.MaxLength, regionalCulture);
        Assert.Contains("4", pinMsg);
        Assert.Contains("8", pinMsg);
        Assert.DoesNotMatch(NonWesternDigits, pinMsg);

        // Arabic Bureau #1784: isolate English ex.Message with FSI/PDI (U+2068..U+2069) in RTL locales.
        var failedMsg = AgentStrings.PairingErrorFailed("Connection refused.", regionalCulture);
        if (expectedRtl)
            Assert.Contains("\u2068Connection refused.\u2069", failedMsg);
        else
            Assert.Contains("Connection refused.", failedMsg);

        // Block page HTML carries UTF-8 charset, proper lang, and RTL/LTR direction.
        var html = AgentStrings.BuildBlockPageHtml(regionalCulture);
        Assert.Contains("<meta charset=\"utf-8\">", html);
        Assert.Contains($"lang=\"{lang}\"", html);
        Assert.Contains(expectedRtl ? "dir=\"rtl\"" : "dir=\"ltr\"", html);
        Assert.Contains($"<h1>{System.Net.WebUtility.HtmlEncode(AgentStrings.WebFilterBlockedHeading(regionalCulture))}</h1>", html);

        // SOS feedback titles resolve localized copy cleanly (#2032: sent, queued, refused, sending).
        Assert.Equal(AgentStrings.SosFeedbackSent(regionalCulture), SosHotkey.FeedbackTitle(new SosFeedback(SosOutcome.sent), regionalCulture));
        Assert.Equal(AgentStrings.SosFeedbackFailed(regionalCulture), SosHotkey.FeedbackTitle(new SosFeedback(SosOutcome.refused), regionalCulture));
        Assert.Equal(AgentStrings.SosNotSentTitle(regionalCulture), SosHotkey.FeedbackTitle(new SosFeedback(SosOutcome.queued), regionalCulture));
        Assert.Equal(AgentStrings.SosFeedbackSending(regionalCulture), SosHotkey.FeedbackTitle(null, regionalCulture));
        if (lang == "en")
        {
            Assert.Equal("Alert sent", AgentStrings.SosFeedbackSent(regionalCulture));
            Assert.Equal("Alert not sent", AgentStrings.SosFeedbackFailed(regionalCulture));
            Assert.Equal("Not sent yet", AgentStrings.SosNotSentTitle(regionalCulture));
            Assert.Equal("OSRA received the alert. If you are in danger, go to a safe place.", AgentStrings.SosSentBody(regionalCulture));
            Assert.StartsWith("This computer can't reach OSRA right now", AgentStrings.SosNotSentBody(regionalCulture));
        }

        // #2032: long SOS toast bodies exist in all seven catalogs; en, fr, tr, ur, id and ms are supplied,
        // so only ar keeps the short title (FeedbackBody empty) until the Arabic Bureau's lines arrive.
        foreach (var key in new[] { "SosSentBody", "SosNotSentBody", "SosFailedBody", "SosExpiredBody" })
        {
            Assert.False(string.IsNullOrWhiteSpace(AgentStrings.Get(key, regionalCulture)), $"{regionalTag}.{key} empty");
        }
        var bodySupplied = lang is "en" or "fr" or "tr" or "ur" or "id" or "ms";
        Assert.Equal(bodySupplied, AgentStrings.SosBodySupplied(regionalCulture));
        if (bodySupplied && lang != "en")
            Assert.NotEqual(AgentStrings.SosSentBody(new CultureInfo("en")), AgentStrings.SosSentBody(regionalCulture));
    }

    // Mutant: replacing `c.TwoLetterISOLanguageName is "ar" or "ur"` with `"ar"` alone fails
    // the ur / ur-PK IsRtl and ApplyFormDirection assertions immediately; adding back a blind
    // `|| c.TextInfo.IsRightToLeft` fallback fails the unsupported-RTL-fallback (he-IL -> EN LTR) row.
    [Fact]
    public void IsRtlAndApplyFormDirectionProtectUrduAndKeepEnglishFallbackLtr()
    {
        var ur = new CultureInfo("ur");
        var urPk = new CultureInfo("ur-PK");
        var arEg = new CultureInfo("ar-EG");
        var enUs = new CultureInfo("en-US");
        var heIl = new CultureInfo("he-IL");

        Assert.True(AgentStrings.IsRtl(ur));
        Assert.True(AgentStrings.IsRtl(urPk));
        Assert.True(AgentStrings.IsRtl(arEg));
        Assert.False(AgentStrings.IsRtl(enUs));
        Assert.False(AgentStrings.IsRtl(heIl));
        Assert.Contains("lang=\"en\" dir=\"ltr\"", AgentStrings.BuildBlockPageHtml(heIl));

        using (var urForm = new Form())
        {
            AgentStrings.ApplyFormDirection(urForm, urPk);
            Assert.Equal(RightToLeft.Yes, urForm.RightToLeft);
            Assert.True(urForm.RightToLeftLayout);
        }

        using (var arForm = new Form())
        {
            AgentStrings.ApplyFormDirection(arForm, arEg);
            Assert.Equal(RightToLeft.Yes, arForm.RightToLeft);
            Assert.True(arForm.RightToLeftLayout);
        }

        using (var enForm = new Form())
        {
            AgentStrings.ApplyFormDirection(enForm, enUs);
            Assert.NotEqual(RightToLeft.Yes, enForm.RightToLeft);
            Assert.False(enForm.RightToLeftLayout);
        }
    }

    // Mutant: inline a hard-coded English user-visible UI string back into any of the 7 UI service files.
    [Fact]
    public void UserFacingServiceFilesContainNoHardCodedUiStrings()
    {
        var servicesDir = Path.Combine(LocateDesktopRoot(), "Services");
        var checks = new (string File, string[] Forbidden)[]
        {
            ("PairingDialog.cs", ["\"OSRA — Pair this device\"", "\"Pairing code:\"", "\"Parent PIN:\"", "\"Enter the 6-digit pairing code.\"", "\"The two PIN entries do not match.\""]),
            ("PairingService.cs", ["\"This code is already being used", "\"Your parent needs to give consent", "\"Your parent declined this PC", "\"The code expired before your parent"]),
            ("LockOverlay.cs", ["\"Unlock\""]),
            ("ScreenTimeEnforcer.cs", ["\"Bedtime active.", "\"Screen time limit reached."]),
            ("TrayCommandRouter.cs", ["\"OSRA — Locked\"", "\"OSRA — Paused\"", "\"This PC was locked", "\"This PC was paused", "\"Wind-down: screen locked.\""]),
            ("SosHotkey.cs", ["\"SOS sent to your parent\"", "\"Couldn't send the SOS. Trying again.\"", "\"Sending SOS to your parent…\"", "\"OSRA SOS\""]),
            ("WebFilterProxy.cs", ["Blocked by OSRA"]),
        };

        foreach (var (file, forbidden) in checks)
        {
            var src = File.ReadAllText(Path.Combine(servicesDir, file));
            foreach (var literal in forbidden)
            {
                Assert.DoesNotContain(literal, src);
            }
        }
    }
}
