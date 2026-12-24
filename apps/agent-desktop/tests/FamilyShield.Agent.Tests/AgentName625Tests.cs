using System.Xml.Linq;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #625 / #2078: everything a person sees on Windows names the app "OSRA Kids"; the Arabic resource
/// is the Arabic Bureau's name. Folder, file, process and service names stay unchanged.
/// Mutant: revert any AppName to plain "OSRA", or the tray/library Product or file description to "OSRA".
/// </summary>
public sealed class AgentName625Tests
{
    private const string English = "OSRA Kids";
    private const string Arabic = "أسرة للأطفال";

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

    private static string ReadAppName(string resxPath)
    {
        var doc = XDocument.Load(resxPath);
        return doc.Root!
            .Elements("data")
            .Single(el => el.Attribute("name")!.Value == "AppName")
            .Element("value")!.Value;
    }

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
