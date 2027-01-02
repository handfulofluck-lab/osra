using System.Net;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #624: what the filter changes on a computer and how all of it goes back. The registry and the connections are in
/// memory. That Windows itself does the same is checked by <c>run-windows-web-filter.ps1</c> on a real Windows machine.
/// </summary>
public sealed class WebFilterSettingsTests
{
    private const string OurList = "127.0.0.1,192.168.1.1,1.1.1.1,8.8.8.8";
    private static readonly DnsFilterTable Rules = new(safeSearch: true, blocked: ["bad.example"]);

    // Mutants: point the connections at the resolver before it answers; close the firewall before DNS has moved;
    // take the resolver away before the firewall opens.
    [Fact]
    public void ThePartsGoInAndOutInTheSafeOrder()
    {
        var filter = new FakeFilter();
        filter.Controller.Enforce(Rules);
        Assert.Equal(["resolver on", "dns 127.0.0.1", "firewall on"], filter.Computer.Log);
        filter.Computer.Log.Clear();
        filter.Controller.Release();
        Assert.Equal(["firewall off", "dns back", "resolver off"], filter.Computer.Log);
    }

    // The heart of "a crash never takes the internet away". Mutant: write 127.0.0.1 alone.
    [Fact]
    public void TheListItselfCarriesWorkingServersForTheTimeAfterACrash()
    {
        var filter = new FakeFilter();
        filter.Controller.Enforce(Rules);
        Assert.Equal(OurList, filter.Computer.Dns());
        Assert.Equal(["192.168.1.1", "1.1.1.1", "8.8.8.8"], filter.Dns.Upstreams.Select(a => a.ToString()).Take(3));
    }

    // Mutant: leave anything behind, or put a wrong value back.
    [Theory]
    [InlineData("")]
    [InlineData("9.9.9.9,149.112.112.112")]
    public void ReleaseLeavesTheComputerAsItWas(string fixedServers)
    {
        var filter = new FakeFilter();
        var registry = filter.Computer.Registry;
        registry.Set(FakeComputer.Key4 + FakeComputer.Wifi, "NameServer", fixedServers);
        registry.Set(BrowserPolicies.Chrome, "ForceYouTubeRestrict", 1);
        registry.Set(BrowserPolicies.Chrome, "HomepageLocation", "https://family.example");
        var before = registry.Snapshot();
        filter.Controller.Enforce(Rules);
        Assert.NotEqual(before, registry.Snapshot());
        filter.Controller.Release();
        // Only the note of the last list stays for the next start, and a removal takes that too.
        Assert.Equal(before, registry.Snapshot().Where(v => !v.Key.StartsWith(AdapterDns.LastPath, StringComparison.Ordinal)).ToDictionary());
        filter.Controller.ReleaseForGood();
        Assert.Equal(before, registry.Snapshot());
    }

    // The service has stopped, and long after its last look Windows brings our list back. Mutants: throw the record away at the
    // stop; use it although the family chose another list; forget one of the two kinds of address; keep it after the next start.
    [Theory]
    [InlineData(false, null)]
    [InlineData(true, null)]
    [InlineData(false, "10.0.0.53")]
    [InlineData(true, "10.0.0.53")]
    [InlineData(false, "")]
    [InlineData(true, "")]
    public void AListOfOursThatComesBackLongAfterTheStopIsStillReplacedByTheFamilys(bool removal, string? chosen)
    {
        var filter = new FakeFilter();
        var registry = filter.Computer.Registry;
        DnsSlot v4 = new(false, false), v6 = new(true, false);
        registry.Set(FakeComputer.Key4 + FakeComputer.Wifi, "NameServer", "9.9.9.9");
        registry.Set(FakeComputer.Key6 + FakeComputer.Wifi, "NameServer", "2620:fe::fe");
        filter.Controller.Enforce(Rules);
        var (ours4, ours6) = (filter.Computer.Dns(), filter.Computer.Dns(v6: true));
        Assert.StartsWith("::1,", ours6);
        filter.Controller.Suspend();
        Assert.Equal(("9.9.9.9", "2620:fe::fe"), (filter.Computer.Dns(), filter.Computer.Dns(v6: true)));

        // The family's choice is for IPv4 only, so each kind is judged by itself.
        filter.Computer.SetServers(FakeComputer.Wifi, v4, chosen ?? ours4);
        filter.Computer.SetServers(FakeComputer.Wifi, v6, ours6);
        var later = filter.NewController(out var dns);
        if (removal) later.ReleaseForGood();
        else
        {
            Assert.False(later.Enforce(Rules));
            Assert.Equal(chosen is null ? "9.9.9.9" : chosen.Length == 0 ? "192.168.1.1" : chosen, dns.Upstreams[0].ToString());
            Assert.Empty(registry.Names(AdapterDns.LastPath));
            later.Suspend();
        }
        Assert.Equal((chosen ?? "9.9.9.9", "2620:fe::fe"), (filter.Computer.Dns(), filter.Computer.Dns(v6: true)));
        if (removal) Assert.Empty(registry.Names(AdapterDns.LastPath));
    }

    // Mutant: keep the first list although the family chose another one while the plan was paused.
    [Fact]
    public void AChoiceMadeWhileThePlanIsPausedIsTheOneToKeep()
    {
        var filter = new FakeFilter();
        filter.Controller.Enforce(Rules);
        var ours = filter.Computer.Dns();
        filter.Controller.Release();
        filter.Computer.SetServers(FakeComputer.Wifi, new DnsSlot(false, false), "10.0.0.53");
        filter.Controller.Release();
        filter.Computer.SetServers(FakeComputer.Wifi, new DnsSlot(false, false), ours);
        filter.Controller.Release();
        Assert.Equal("10.0.0.53", filter.Computer.Dns());
    }

    // Mutant: save our own list as the earlier setting when a second run finds it.
    [Fact]
    public void ANewRunAfterACrashStillKnowsTheEarlierSetting()
    {
        var filter = new FakeFilter();
        var registry = filter.Computer.Registry;
        registry.Set(FakeComputer.Key4 + FakeComputer.Wifi, "NameServer", "9.9.9.9");
        var before = registry.Snapshot();
        filter.Controller.Enforce(Rules);
        filter.Firewall.Active = false; // the process died and took the rules with it
        var second = filter.NewController(out var dns);
        Assert.False(second.Enforce(Rules));
        Assert.Equal("9.9.9.9", dns.Upstreams[0].ToString());
        filter.Firewall.Active = false;
        filter.NewController(out _).ReleaseForGood(); // the uninstaller after a second crash
        Assert.Equal(before, registry.Snapshot());
    }

    // Mutant: need the saved setting to recognise our own list.
    [Fact]
    public void OurListIsRemovedEvenWhenTheSavedSettingIsLost()
    {
        var filter = new FakeFilter();
        filter.Controller.Enforce(Rules);
        foreach (var key in filter.Computer.Registry.SubKeys(AdapterDns.JournalPath))
            filter.Computer.Registry.DeleteKey($@"{AdapterDns.JournalPath}\{key}");
        filter.Computer.Registry.DeleteKey(AdapterDns.JournalPath);
        filter.NewController(out _).Release();
        Assert.Equal("", filter.Computer.Dns());
    }

    // Mutant: write the saved value over a choice that was made later.
    [Fact]
    public void WhatSomebodyElseSetSinceIsLeftAlone()
    {
        var filter = new FakeFilter();
        var registry = filter.Computer.Registry;
        filter.Controller.Enforce(Rules);
        registry.Set(FakeComputer.Key4 + FakeComputer.Wifi, "NameServer", "10.0.0.53");
        registry.Set(BrowserPolicies.Edge, "ForceBingSafeSearch", 1);
        filter.Controller.Release();
        Assert.Equal("10.0.0.53", filter.Computer.Dns());
        Assert.Equal(1, registry.Get(BrowserPolicies.Edge, "ForceBingSafeSearch"));
        Assert.Null(registry.Get(BrowserPolicies.Edge, "DnsOverHttpsMode"));
    }

    // Mutants: do not repair; report a repair of nothing; report the network's own change as tampering.
    [Theory]
    [InlineData("dns")]
    [InlineData("firewall")]
    [InlineData("policy")]
    public void AChangeIsRepairedAndReportedOnce(string part)
    {
        var filter = new FakeFilter();
        var registry = filter.Computer.Registry;
        Assert.False(filter.Controller.Enforce(Rules));
        Assert.False(filter.Controller.Enforce(Rules));
        if (part == "dns") registry.Set(FakeComputer.Key4 + FakeComputer.Wifi, "NameServer", "9.9.9.9");
        if (part == "firewall") filter.Firewall.Active = false;
        if (part == "policy") registry.Delete(BrowserPolicies.Chrome, "DnsOverHttpsMode");
        Assert.True(filter.Controller.Enforce(Rules));
        Assert.True(filter.On);
        Assert.Equal("off", registry.Get(BrowserPolicies.Chrome, "DnsOverHttpsMode"));
        Assert.False(filter.Controller.Enforce(Rules));
    }

    [Fact]
    public void ANewNetworkAndANewConnectionAreFollowedWithoutAnAlert()
    {
        var filter = new FakeFilter();
        var computer = filter.Computer;
        filter.Controller.Enforce(Rules);
        computer.Registry.Set(FakeComputer.Key4 + FakeComputer.Wifi, "DhcpNameServer", "10.1.1.1 10.1.1.2");
        computer.Adapters.Add(new AdapterInfo(FakeComputer.Cable, true, true, V4: true, V6: false, []));
        computer.Registry.Set(FakeComputer.Key4 + FakeComputer.Cable, "DhcpNameServer", "172.16.0.1");
        Assert.False(filter.Controller.Enforce(Rules));
        Assert.Equal("127.0.0.1,10.1.1.1,10.1.1.2,1.1.1.1,8.8.8.8", computer.Dns());
        Assert.Equal("127.0.0.1,172.16.0.1,1.1.1.1,8.8.8.8", computer.Dns(FakeComputer.Cable));
        filter.Controller.Release();
        Assert.Equal(("", ""), (computer.Dns(), computer.Dns(FakeComputer.Cable)));
    }

    // Mutants: skip IPv6; give an IPv6 list to a connection that has no IPv6 server.
    [Fact]
    public void IPv6IsMovedOnlyWhereTheConnectionUsesIt()
    {
        var filter = new FakeFilter();
        filter.Controller.Enforce(Rules);
        Assert.Equal("", filter.Computer.Dns(v6: true));
        filter.Computer.Registry.Set(FakeComputer.Key6 + FakeComputer.Wifi, "Dhcpv6DNSServers",
            IPAddress.Parse("2001:db8::53").GetAddressBytes());
        filter.Controller.Enforce(Rules);
        Assert.Equal("::1,2001:db8::53,2606:4700:4700::1111,2001:4860:4860::8888", filter.Computer.Dns(v6: true));
        filter.Controller.Release();
        Assert.Equal("", filter.Computer.Dns(v6: true));
    }

    // Windows 11 keeps one more list for a single network, and it wins. Mutant: ignore it.
    [Fact]
    public void AListForOneNetworkIsMovedAndPutBackToo()
    {
        var filter = new FakeFilter();
        filter.Computer.Registry.Set(FakeComputer.Key4 + FakeComputer.Wifi, "ProfileNameServer", "9.9.9.9");
        filter.Controller.Enforce(Rules);
        Assert.StartsWith("127.0.0.1,9.9.9.9,", filter.Computer.Dns(value: "ProfileNameServer"));
        filter.Controller.Release();
        Assert.Equal("9.9.9.9", filter.Computer.Dns(value: "ProfileNameServer"));
    }

    // Mutants: write only the registry for a connection in use, and Windows keeps asking a resolver that has gone; try
    // again and again; wait for one that is unplugged.
    [Theory]
    [InlineData(true, 1, 2)]
    [InlineData(true, 9, 2)]
    [InlineData(false, 9, 1)]
    public void AListThatWindowsDoesNotTakeBackIsTriedOnceMore(bool inUse, int refusals, int tries)
    {
        var filter = new FakeFilter();
        filter.Computer.Adapters.Add(new AdapterInfo(FakeComputer.Cable, true, false, V4: true, V6: false, []));
        filter.Controller.Enforce(Rules);
        Assert.StartsWith("127.0.0.1,", filter.Computer.Dns(FakeComputer.Cable));
        if (!inUse) filter.Computer.Adapters[1] = filter.Computer.Adapters[1] with { Up = false };
        var asked = 0;
        filter.Computer.Refuses = id => id == FakeComputer.Cable && ++asked <= refusals;
        filter.Controller.Release();
        Assert.Equal(tries, asked);
        Assert.Equal("", filter.Computer.Dns(FakeComputer.Cable));
    }

    // Mutants: don't look again; look only once; put back the saved list over one that somebody chose meanwhile.
    [Theory]
    [InlineData("", "")]
    [InlineData("9.9.9.9", "9.9.9.9")]
    public void AListOfOursThatComesBackIsTakenAwayAgain(string chosen, string expected)
    {
        var filter = new FakeFilter();
        filter.Controller.Enforce(Rules);
        var ours = filter.Computer.Dns();
        if (chosen.Length > 0) filter.Computer.SetServers(FakeComputer.Wifi, new DnsSlot(false, false), chosen);
        var waits = 0;
        filter.Waited = () =>
        {
            if (++waits is 3 or 6) filter.Computer.SetServers(FakeComputer.Wifi, new DnsSlot(false, false), ours);
        };
        filter.Controller.Suspend();
        Assert.True(waits >= 6);
        Assert.Equal(expected, filter.Computer.Dns());

        // Every check of a paused plan comes here too. Mutant: wait each time.
        waits = 0;
        filter.Controller.Release();
        Assert.Equal(0, waits);

        // The removal comes after the service has put everything back. Mutant: look only where something was saved.
        filter.Controller.ReleaseForGood();
        Assert.True(waits >= 6);
        Assert.Equal(expected, filter.Computer.Dns());
    }

    // Mutants: go on with the firewall closed although the connection that carries the internet was not moved;
    // stop for an idle one; report the idle one as tampering at the next check.
    [Fact]
    public void AConnectionThatCannotBeSetStopsTheFilterOnlyWhenItCarriesTheInternet()
    {
        var filter = new FakeFilter();
        filter.Computer.Refuses = id => id == FakeComputer.Wifi;
        Assert.ThrowsAny<Exception>(() => filter.Controller.Enforce(Rules));
        Assert.False(filter.Firewall.Active);

        filter = new FakeFilter();
        filter.Computer.Adapters.Add(new AdapterInfo(FakeComputer.Cable, false, false, true, false, []));
        filter.Computer.Refuses = id => id == FakeComputer.Cable;
        Assert.False(filter.Controller.Enforce(Rules));
        Assert.False(filter.Controller.Enforce(Rules));
        Assert.True(filter.On);
    }

    // Mutants: keep port 53 closed while Windows asks another server, so nothing resolves at all; give up at once,
    // while Windows is still taking the new setting.
    [Fact]
    public void TheFilterGivesUpWhenWindowsDoesNotUseIt()
    {
        var filter = new FakeFilter();
        filter.Computer.IgnoresLocalResolver = true;
        filter.Controller.Enforce(Rules);
        filter.Controller.Enforce(Rules);
        filter.Milliseconds = 10_000;
        Assert.ThrowsAny<Exception>(() => filter.Controller.Enforce(Rules));
    }

    // Mutants: loosen a stricter level; keep SafeSearch after the parent turned it off.
    [Fact]
    public void BrowserSettingsFollowTheRulesAndNeverLoosen()
    {
        var registry = new FakeRegistry();
        registry.Set(BrowserPolicies.Edge, "ForceYouTubeRestrict", 2);
        var policies = new BrowserPolicies(registry, NullLogger.Instance);
        policies.Apply(new DnsFilterTable(safeSearch: true, youtubeMode: "moderate"));
        Assert.Equal(1, registry.Get(BrowserPolicies.Chrome, "ForceYouTubeRestrict"));
        Assert.Equal(2, registry.Get(BrowserPolicies.Edge, "ForceYouTubeRestrict"));
        Assert.Equal((0, 1), (registry.Get(BrowserPolicies.FirefoxDns, "Enabled"), registry.Get(BrowserPolicies.FirefoxDns, "Locked")));

        Assert.False(policies.Apply(new DnsFilterTable(safeSearch: true, youtubeMode: "strict")));
        Assert.Equal(2, registry.Get(BrowserPolicies.Chrome, "ForceYouTubeRestrict"));

        Assert.False(policies.Apply(DnsFilterTable.Open));
        Assert.Null(registry.Get(BrowserPolicies.Chrome, "ForceGoogleSafeSearch"));
        Assert.Null(registry.Get(BrowserPolicies.Chrome, "ForceYouTubeRestrict"));
        Assert.Equal(2, registry.Get(BrowserPolicies.Edge, "ForceYouTubeRestrict"));
        Assert.Equal("off", registry.Get(BrowserPolicies.Edge, "DnsOverHttpsMode"));
    }

    // The service stops for an update or a restart. Mutant: drop the browser settings, and a browser starts its own DNS.
    [Fact]
    public void ASuspendedFilterGivesDnsBackAndKeepsTheBrowserSettings()
    {
        var filter = new FakeFilter();
        filter.Controller.Enforce(Rules);
        filter.Controller.Suspend();
        Assert.True(filter.Off);
        Assert.Equal("off", filter.Computer.Registry.Get(BrowserPolicies.Chrome, "DnsOverHttpsMode"));
    }

    // The port stays the service's own while the family has the filter, and nobody's afterwards. Mutants: take it only
    // after the resolver has started; give it back at a stop or after a failure; keep it after the end.
    [Fact]
    public void ThePortIsKeptForTheServiceUntilTheEnd()
    {
        var filter = new FakeFilter();
        filter.Server.Fails = new InvalidOperationException("in use");
        Assert.ThrowsAny<Exception>(() => filter.Controller.Enforce(Rules));
        Assert.True(filter.Firewall.PortReserved);
        filter.Server.Fails = null;
        filter.Controller.Enforce(Rules);
        filter.Controller.Suspend();
        Assert.True(filter.Firewall.PortReserved);
        filter.NewController(out _).Release(); // the uninstaller, without a filter of its own
        Assert.False(filter.Firewall.PortReserved);
    }

    // Mutants: flush never, so an unblocked site stays closed; flush at every check, so the network slows down.
    [Fact]
    public void WindowsForgetsItsAnswersOnlyWhenTheRulesChange()
    {
        var filter = new FakeFilter();
        filter.Controller.Enforce(Rules);
        filter.Controller.Enforce(new DnsFilterTable(safeSearch: true, blocked: ["bad.example"]));
        Assert.Equal(1, filter.Computer.Flushes);
        filter.Controller.Enforce(DnsFilterTable.Open);
        Assert.Equal(2, filter.Computer.Flushes);
    }

    // ---- What the first filter left behind ----

    private const string User = @"HKU\S-1-5-21-1-2-3-1001";
    private const string Internet = @"\Software\Microsoft\Windows\CurrentVersion\Internet Settings";
    private const string Roots = @"\Software\Microsoft\SystemCertificates\Root\Certificates\";

    // Mutants: clear any proxy that is on (as the old code did); leave the second copy in Connections.
    [Theory]
    [InlineData("127.0.0.1:8877", true)]
    [InlineData("proxy.school.example:8080", false)]
    [InlineData("127.0.0.1:8888", false)]
    public void OnlyOsrasOwnOldProxyIsRemoved(string proxy, bool removed)
    {
        var registry = new FakeRegistry();
        registry.Set(User + Internet, "ProxyEnable", 1);
        registry.Set(User + Internet, "ProxyServer", proxy);
        registry.Set(User + Internet + @"\Connections", "DefaultConnectionSettings", Encoding.ASCII.GetBytes("F\0\0" + proxy));
        registry.Set(User + Internet + @"\Connections", "SavedLegacySettings", new byte[] { 1, 2 });
        var before = registry.Snapshot();
        Clean(registry);
        if (!removed)
        {
            Assert.Equal(before, registry.Snapshot());
            return;
        }
        Assert.Equal(0, registry.Get(User + Internet, "ProxyEnable"));
        Assert.Null(registry.Get(User + Internet, "ProxyServer"));
        Assert.Null(registry.Get(User + Internet + @"\Connections", "DefaultConnectionSettings"));
        Assert.NotNull(registry.Get(User + Internet + @"\Connections", "SavedLegacySettings"));
    }

    // Mutants: remove every root; match a part of the name.
    [Theory]
    [InlineData("CN=OSRA Test Root", true)]
    [InlineData(OldProxyCleanup.LegacyRootSubject, true)]
    [InlineData("CN=OSRA Test Root 2", false)]
    [InlineData("CN=Some Company Root", false)]
    public void OnlyOsrasOldRootCertificateIsRemoved(string subject, bool removed)
    {
        using var key = RSA.Create(2048);
        using var root = new CertificateRequest(subject, key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1)
            .CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(1));
        var registry = new FakeRegistry();
        registry.Set(User + Roots + "AB12", "Blob", Part(3, new byte[20]).Concat(Part(32, root.RawData)).ToArray());
        registry.Set(User + Roots + "FFFF", "Blob", new byte[] { 32, 0, 0, 0, 1, 0, 0, 0, 255, 255, 255, 255, 1 });
        Clean(registry);
        Assert.Equal(removed, registry.Get(User + Roots + "AB12", "Blob") is null);
        Assert.NotNull(registry.Get(User + Roots + "FFFF", "Blob"));
    }

    private static byte[] Part(uint id, byte[] data) =>
        [.. BitConverter.GetBytes(id), .. BitConverter.GetBytes(1u), .. BitConverter.GetBytes((uint)data.Length), .. data];

    // Every entry can be written by the person whose account it is. Mutants: open a file with a private key; remove the
    // keys below an entry; stop at the first entry that fails; read any number of entries.
    [Fact]
    public void MadeUpCertificateEntriesAreLeftAloneAndDoNotStopTheCleanUp()
    {
        using var key = RSA.Create(2048);
        using var root = new CertificateRequest("CN=OSRA Test Root", key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1)
            .CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(1));
        var registry = new FakeRegistry();
        registry.Set(User + Roots + "AA01", "Blob", Part(32, root.Export(X509ContentType.Pfx)));
        registry.Set(User + Roots + "AA02", "Blob", Part(32, root.RawData));
        registry.Set(User + Roots + @"AA02\Below", "Mine", "stays");
        registry.Set(User + Roots + "AA03", "Blob", Part(32, root.RawData));
        Clean(registry);
        Assert.NotNull(registry.Get(User + Roots + "AA01", "Blob"));
        Assert.Equal("stays", registry.Get(User + Roots + @"AA02\Below", "Mine"));
        Assert.Null(registry.Get(User + Roots + "AA03", "Blob"));

        registry.Set(User + Roots + "AA03", "Blob", Part(32, root.RawData));
        for (var i = 0; i < OldProxyCleanup.MostCertificates; i++) registry.Set(User + Roots + $"B{i}", "Blob", new byte[1]);
        Clean(registry);
        Assert.NotNull(registry.Get(User + Roots + "AA03", "Blob"));
    }

    // It runs every minute. Mutants: say nothing about a skipped account; say it every minute; keep quiet about a change.
    [Fact]
    public void ASkippedAccountIsToldInTheLogOnce()
    {
        var registry = new FakeRegistry();
        for (var i = 0; i <= OldProxyCleanup.MostCertificates; i++) registry.Set(User + Roots + $"B{i}", "Blob", new byte[1]);
        var log = new Lines();
        var clean = new OldProxyCleanup(registry, log, Path.Combine(Path.GetTempPath(), $"osra-none-{Guid.NewGuid():N}.pfx"));
        clean.Run();
        clean.Run();
        Assert.StartsWith("1 accounts were skipped", Assert.Single(log.All));

        const string other = @"HKU\S-1-5-21-1-2-3-1002";
        for (var i = 0; i <= OldProxyCleanup.MostCertificates; i++) registry.Set(other + Roots + $"B{i}", "Blob", new byte[1]);
        clean.Run();
        Assert.StartsWith("2 accounts were skipped", log.All[^1]);
    }

    internal sealed class Lines : ILogger
    {
        public List<string> All { get; } = [];
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;
        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception,
            Func<TState, Exception?, string> formatter) => All.Add(formatter(state, exception));
    }

    private static void Clean(FakeRegistry registry)
    {
        var file = Path.Combine(Path.GetTempPath(), $"osra-old-root-{Guid.NewGuid():N}.pfx");
        File.WriteAllText(file, "old");
        new OldProxyCleanup(registry, NullLogger.Instance, file).Run();
        Assert.False(File.Exists(file));
    }

    // Mutant: a package or a file of the old filter comes back.
    [Fact]
    public void NothingOfTheOldFilterIsLeftInTheCode()
    {
        var root = new DirectoryInfo(AppContext.BaseDirectory);
        while (root is not null && !File.Exists(Path.Combine(root.FullName, "FamilyShield.Agent.csproj"))) root = root.Parent;
        Assert.NotNull(root);
        Assert.DoesNotContain("Titanium", File.ReadAllText(Path.Combine(root.FullName, "FamilyShield.Agent.csproj")));
        Assert.False(File.Exists(Path.Combine(root.FullName, "reset-proxy.bat")));
        foreach (var file in Directory.EnumerateFiles(Path.Combine(root.FullName, "Services"), "*.cs", SearchOption.AllDirectories))
        {
            var source = File.ReadAllText(file);
            Assert.DoesNotContain("StoreName.Root", source);
            Assert.DoesNotContain("CreateSelfSigned", source);
        }
    }
}
