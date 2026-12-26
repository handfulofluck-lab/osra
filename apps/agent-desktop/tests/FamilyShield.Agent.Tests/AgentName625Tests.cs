using System.Xml.Linq;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #625 / #2078: everything a person sees on Windows names the child's app "OSRA Kids"; the Arabic
/// resource is the Arabic Bureau's name. Folder, file, process and service names stay unchanged.
/// Mutant: revert any AppName to plain "OSRA", the tray/library Product or file description to "OSRA",
/// or any child-facing text to "OSRA" without "Kids" (Arabic: «تطبيق أسرة» without «للأطفال»).
/// </summary>
public sealed class AgentName625Tests
{
    private const string English = "OSRA Kids";
    private const string Arabic = "أسرة للأطفال";

    private static readonly string[] ChildVisibleKeys =
    {
        "PairingTitle",
        "OverlayLockedTitle",
        "OverlayPausedTitle",
        "SosToastTitle",
        "WebFilterBlockedHeading",
    };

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

    private static Dictionary<string, string> ReadResx(string resxPath)
    {
        var doc = XDocument.Load(resxPath);
        return doc.Root!
            .Elements("data")
            .ToDictionary(
                el => el.Attribute("name")!.Value,
                el => el.Element("value")!.Value,
                StringComparer.Ordinal);
    }

    private static string ReadAppName(string resxPath) => ReadResx(resxPath)["AppName"];

    [Fact]
    public void AppNameIsOsraKidsInEveryVisibleLocaleAndTheBureauNameInArabic()
    {
        var resDir = Path.Combine(LocateDesktopRoot(), "Resources");
        Assert.Equal(English, ReadAppName(Path.Combine(resDir, "AgentStrings.resx")));
        foreach (var lang in new[] { "fr", "id", "ms", "tr", "ur" })
        {
            Assert.Equal(English, ReadAppName(Path.Combine(resDir, $"AgentStrings.{lang}.resx")));
        }
        Assert.Equal(Arabic, ReadAppName(Path.Combine(resDir, "AgentStrings.ar.resx")));
    }

    [Fact]
    public void ChildVisibleTextsNameOsraKidsAndNeverPlainOsra()
    {
        var resDir = Path.Combine(LocateDesktopRoot(), "Resources");
        foreach (var lang in new[] { "en", "fr", "id", "ms", "tr", "ur" })
        {
            var fileName = lang == "en" ? "AgentStrings.resx" : $"AgentStrings.{lang}.resx";
            var catalog = ReadResx(Path.Combine(resDir, fileName));
            foreach (var key in ChildVisibleKeys)
            {
                var value = catalog[key];
                Assert.Contains(English, value);
                Assert.DoesNotContain("OSRA", value.Replace(English, string.Empty));
            }
        }

        var ar = ReadResx(Path.Combine(resDir, "AgentStrings.ar.resx"));
        foreach (var key in new[] { "PairingTitle", "OverlayLockedTitle", "OverlayPausedTitle", "WebFilterBlockedHeading" })
        {
            Assert.Contains("تطبيق أسرة للأطفال", ar[key]);
            Assert.DoesNotContain("تطبيق أسرة", ar[key].Replace("تطبيق أسرة للأطفال", string.Empty));
        }
        Assert.Equal("نداء استغاثة", ar["SosToastTitle"]);

        // The parent's app keeps its own name in the consent sentence.
        Assert.Equal(
            "Your parent needs to give consent in the OSRA app before this PC can be paired.",
            ReadResx(Path.Combine(resDir, "AgentStrings.resx"))["PairingRefusedConsentRequired"]);
    }

    [Fact]
    public void TrayAndSharedLibraryProductAndFileDescriptionSayOsraKids()
    {
        var root = LocateDesktopRoot();
        foreach (var path in new[]
        {
            Path.Combine(root, "FamilyShield.Agent.csproj"),
            Path.Combine(root, "src", "OSRA", "OSRA.csproj"),
        })
        {
            var project = File.ReadAllText(path);
            Assert.Contains("<Product>OSRA Kids</Product>", project);
            Assert.Contains("<AssemblyTitle>OSRA Kids</AssemblyTitle>", project);
        }
    }

    [Fact]
    public void ProcessAndServiceNamesStayUnchanged()
    {
        var root = LocateDesktopRoot();
        Assert.Contains("<AssemblyName>OSRA</AssemblyName>", File.ReadAllText(Path.Combine(root, "src", "OSRA", "OSRA.csproj")));
        Assert.Contains("<AssemblyName>OSRA.Service</AssemblyName>", File.ReadAllText(Path.Combine(root, "src", "OSRA.Service", "OSRA.Service.csproj")));
    }
}
