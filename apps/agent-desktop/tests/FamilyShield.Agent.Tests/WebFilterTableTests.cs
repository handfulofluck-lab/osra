using System.Net;
using System.Net.Sockets;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;
using Xunit.Abstractions;

namespace FamilyShield.Agent.Tests;

/// <summary>#624: what the filter decides for a name, and the DNS messages it writes. The rules match Android's.</summary>
public sealed class WebFilterTableTests
{
    private const int MaxPortBindAttempts = 10;
    private const int RetryPortRangeStart = 20_000;
    private const int RetryPortRangeEnd = 45_000;
    private const int RetryPortBandCount = MaxPortBindAttempts - 1;
    private readonly ITestOutputHelper _output;

    public WebFilterTableTests(ITestOutputHelper output) => _output = output;
    private static DnsFilterTable Table(bool paused = false, bool safeSearch = false, string? youtube = "off") => new(
        paused, safeSearch, youtube,
        allowed: ["good.bad.example", "school.example"],
        blocked: ["bad.example", "*.star.example.", "UPPER.example", "حظر.example"],
        categoryDomains: [new("casino.example", "Gambling"), new("school.example", "gambling")],
        helplines: [new("childline.example", "childline")],
        apiHost: "api.osratech.com");

    // Mutants: match by plain ending (notbad.example); match only the exact name; block before allow.
    [Theory]
    [InlineData("bad.example", "Sink", "blocked_domain")]
    [InlineData("WWW.Bad.Example.", "Sink", "blocked_domain")]
    [InlineData("notbad.example", "Forward", "")]
    [InlineData("good.bad.example", "Forward", "")]
    [InlineData("a.good.bad.example", "Forward", "")]
    [InlineData("star.example", "Sink", "blocked_domain")]
    [InlineData("upper.example", "Sink", "blocked_domain")]
    [InlineData("xn--sgbiu.example", "Sink", "blocked_domain")]
    [InlineData("m.casino.example", "Sink", "category:gambling")]
    [InlineData("school.example", "Forward", "")]
    [InlineData("other.example", "Forward", "")]
    [InlineData("", "Forward", "")]
    public void Decides(string name, string action, string reason)
    {
        var decision = Table().Decide(name);
        Assert.Equal((action, reason), (decision.Action.ToString(), decision.Reason));
    }

    // Mutants: let the allowed list or a helpline open during a pause (#617); pause OSRA's own server, so "resume" never arrives.
    [Fact]
    public void APauseClosesAllButOsrasOwnServer()
    {
        var table = Table(paused: true);
        Assert.Equal(DnsAction.NxDomain, table.Decide("other.example").Action);
        Assert.Equal(DnsAction.NxDomain, table.Decide("school.example").Action);
        Assert.Equal(DnsAction.NxDomain, table.Decide("www.osratech.com").Action);
        Assert.Equal(DnsAction.Forward, table.Decide("api.osratech.com").Action);
        Assert.Equal(new DnsDecision(DnsAction.NxDomain, Reason: "paused_internet"), table.Decide("www.childline.example"));
        Assert.Equal(new DnsDecision(DnsAction.Forward, Reason: "helpline", HelplineId: "childline"),
            Table().Decide("www.childline.example"));
        var allowedToo = new DnsFilterTable(paused: true, allowed: ["childline.example"], helplines: [new("childline.example", "childline")]);
        Assert.Equal(DnsAction.NxDomain, allowedToo.Decide("childline.example").Action);
    }

    // Mutant: ask the block list before the helplines.
    [Fact]
    public void AHelplineStaysOpenWhenItIsAlsoBlocked()
    {
        var table = new DnsFilterTable(blocked: ["childline.example"], helplines: [new("childline.example", "childline")]);
        Assert.Equal(DnsAction.Forward, table.Decide("childline.example").Action);
    }

    // Mutants: rewrite mail.google.com; drop one engine; swap the two YouTube levels; ignore the SafeSearch default.
    [Theory]
    [InlineData("www.google.com", "forcesafesearch.google.com")]
    [InlineData("google.co.uk", "forcesafesearch.google.com")]
    [InlineData("www.google.ae", "forcesafesearch.google.com")]
    [InlineData("mail.google.com", null)]
    [InlineData("google.example.com", null)]
    [InlineData("www.bing.com", "strict.bing.com")]
    [InlineData("duckduckgo.com", "safe.duckduckgo.com")]
    [InlineData("www.youtube.com", "restrict.youtube.com")]
    [InlineData("forcesafesearch.google.com", null)]
    public void SafeSearchAnswersWithTheEnginesOwnHost(string name, string? target)
    {
        var decision = Table(safeSearch: true, youtube: null).Decide(name);
        Assert.Equal(target, decision.Target);
        Assert.Equal(target is null ? DnsAction.Forward : DnsAction.Rewrite, decision.Action);
    }

    [Fact]
    public void YouTubeFollowsItsOwnLevelAndABlockBeatsIt()
    {
        Assert.Equal("restrictmoderate.youtube.com", Table(youtube: "moderate").Decide("m.youtube.com").Target);
        Assert.Equal(DnsAction.Forward, Table(safeSearch: true, youtube: "off").Decide("m.youtube.com").Action);
        // #825. Mutant: rewrite, or open the enforcement host, before the block.
        var blocked = new DnsFilterTable(youtubeMode: "strict", blocked: ["youtube.com"]);
        Assert.Equal(DnsAction.Sink, blocked.Decide("www.youtube.com").Action);
        Assert.Equal(DnsAction.Sink, blocked.Decide("restrict.youtube.com").Action);
    }

    // Mutant: forward the name, and Firefox switches its own encrypted DNS on.
    [Fact]
    public void FirefoxIsToldToStayOnTheComputersDns() =>
        Assert.Equal(DnsAction.NxDomain, DnsFilterTable.Open.Decide("use-application-dns.net").Action);

    // Mutant: a constant fingerprint, and a site the parent opens stays closed in Windows' saved answers.
    [Fact]
    public void TheFingerprintFollowsTheRulesNotTheirOrder()
    {
        var one = new DnsFilterTable(blocked: ["a.example", "b.example"]);
        Assert.Equal(one.Fingerprint, new DnsFilterTable(blocked: ["b.example", "a.example"]).Fingerprint);
        Assert.NotEqual(one.Fingerprint, new DnsFilterTable(blocked: ["a.example"]).Fingerprint);
        Assert.NotEqual(one.Fingerprint, new DnsFilterTable(allowed: ["a.example", "b.example"]).Fingerprint);
        Assert.NotEqual(one.Fingerprint, new DnsFilterTable(paused: true, blocked: ["a.example", "b.example"]).Fingerprint);
    }

    // ---- The messages ----

    private static readonly byte[] Real = [93, 184, 216, 34];

    private static async Task<byte[]> Ask(DnsFilterTable table, string name, int type = DnsMessage.TypeA,
        Func<byte[], IPAddress, byte[]?>? upstream = null, List<DnsDecision>? seen = null)
    {
        using var resolver = new DnsResolver(() => table, () => [IPAddress.Parse("192.0.2.1"), IPAddress.Parse("192.0.2.2")],
            (d, _) => seen?.Add(d), NullLogger.Instance, 0,
            (query, server, _, _) => Task.FromResult((upstream ?? ((q, _) => AnswerFor(q, Real)))(query, server)));
        return (await resolver.AnswerAsync(DnsMessage.Query(0x1234, name, type), tcp: false, CancellationToken.None))!;
    }

    /// <summary>A server that answers any question with one address.</summary>
    private static byte[] AnswerFor(byte[] query, byte[] address)
    {
        var sink = DnsMessage.Sink(query, DnsMessage.ParseQuestion(query)!);
        address.CopyTo(sink, sink.Length - address.Length);
        return sink;
    }

    // Mutants: forward a blocked name; answer it with another type's record; a long time to live.
    [Fact]
    public async Task ABlockedNameGoesNowhere()
    {
        var answer = await Ask(Table(), "bad.example", upstream: (_, _) => throw new InvalidOperationException("must not be asked"));
        Assert.Equal(new byte[] { 0x12, 0x34 }, answer[..2]);
        Assert.Equal(new byte[4], Assert.Single(DnsMessage.Addresses(answer, DnsMessage.TypeA)));
        Assert.Equal(5, answer[^7]); // seconds to live, low byte
        var six = await Ask(Table(), "bad.example", DnsMessage.TypeAaaa);
        Assert.Equal(new byte[16], Assert.Single(DnsMessage.Addresses(six, DnsMessage.TypeAaaa)));
        // Type 65 could carry the real address.
        var https = await Ask(Table(), "bad.example", DnsMessage.TypeHttps);
        Assert.Equal((DnsMessage.NoError, 0), (DnsMessage.ResponseCode(https), https[7]));
        Assert.Equal(DnsMessage.NameError, DnsMessage.ResponseCode(await Ask(Table(paused: true), "other.example")));
    }

    // Mutant: answer SafeSearch with the unprotected address when the enforcement host cannot be found.
    [Fact]
    public async Task ARewriteCarriesTheEnforcementHostsAddressOrFails()
    {
        var asked = new List<string>();
        var answer = await Ask(Table(safeSearch: true), "www.google.com", upstream: (q, _) =>
        {
            asked.Add(DnsMessage.ParseQuestion(q)!.Name);
            return AnswerFor(q, [216, 239, 38, 120]);
        });
        Assert.Equal(["forcesafesearch.google.com"], asked);
        Assert.Equal(new byte[] { 216, 239, 38, 120 }, Assert.Single(DnsMessage.Addresses(answer, DnsMessage.TypeA)));
        Assert.Equal(2, answer[7]); // the CNAME and the address

        var failed = await Ask(Table(safeSearch: true), "www.google.com", upstream: (_, _) => null);
        Assert.Equal(DnsMessage.ServerFailure, DnsMessage.ResponseCode(failed));
        var https = await Ask(Table(safeSearch: true), "www.google.com", DnsMessage.TypeHttps);
        Assert.Equal(0, https[7]);
    }

    // Mutants: stop at the first server; accept an answer to another question.
    [Fact]
    public async Task TheNextServerIsAskedWhenOneIsSilentOrAnswersSomethingElse()
    {
        var answer = await Ask(DnsFilterTable.Open, "other.example", upstream: (q, server) =>
            server.ToString() == "192.0.2.1"
                ? AnswerFor(DnsMessage.Query(0x1234, "evil.example", DnsMessage.TypeA), [6, 6, 6, 6])
                : AnswerFor(q, Real));
        Assert.Equal(Real, Assert.Single(DnsMessage.Addresses(answer, DnsMessage.TypeA)));
    }

    [Fact]
    public void DamagedMessagesAreNotQuestions()
    {
        var good = DnsMessage.Query(1, "a.example", DnsMessage.TypeA);
        for (var length = 0; length < good.Length; length++) Assert.Null(DnsMessage.ParseQuestion(good.AsSpan(0, length)));
        good[2] |= 0x80; // an answer
        Assert.Null(DnsMessage.ParseQuestion(good));
    }

    // RFC 1035: 255 bytes at most, with the length bytes and the final zero. Mutants: no limit; a limit of 254 or 256.
    [Fact]
    public void ANameLongerThanDnsAllowsIsNotAQuestion()
    {
        static byte[] Named(params int[] labels) =>
            DnsMessage.Query(1, string.Join('.', labels.Select(length => new string('a', length))), DnsMessage.TypeA);
        var longest = Named(63, 63, 63, 61);
        Assert.Equal(12 + 255 + 4, longest.Length);
        Assert.Equal(253, DnsMessage.ParseQuestion(longest)!.Name.Length);
        Assert.Null(DnsMessage.ParseQuestion(Named(63, 63, 63, 62)));
        Assert.Null(DnsMessage.ParseQuestion(Named([.. Enumerable.Repeat(1, 32000)])));
    }

    // Mutant: tell the observer nothing, or tell it about every ordinary site.
    [Fact]
    public async Task OnlyBlockedSitesAndHelplinesAreNoticed()
    {
        var seen = new List<DnsDecision>();
        await Ask(Table(), "other.example", seen: seen);
        Assert.Empty(seen);
        await Ask(Table(), "bad.example", seen: seen);
        await Ask(Table(), "childline.example", seen: seen);
        Assert.Equal(["blocked_domain", "helpline"], seen.Select(d => d.Reason));
    }

    /// <summary>
    /// Picks a free loopback port: attempt 1 requests port 0 so Windows assigns a free ephemeral
    /// port, and attempts 2..<see cref="MaxPortBindAttempts"/> disperse across
    /// <see cref="RetryPortBandCount"/> equal bands in [<see cref="RetryPortRangeStart"/>,
    /// <see cref="RetryPortRangeEnd"/>) in random order so retries jump out of any Windows
    /// UDP-excluded port block. For each candidate, checks TCP, UDP, and IPv6 availability while
    /// the TCP probe is held, disposes the probes, then starts <see cref="DnsResolver"/> on that
    /// port. Every failed attempt is logged with attempt number, port, family, protocol, stage,
    /// and socket error; exhausting all <see cref="MaxPortBindAttempts"/> attempts fails with the
    /// full log.
    /// </summary>
    private DnsResolver StartOnAFreePort(
        Func<byte[], IPAddress, bool, CancellationToken, Task<byte[]?>>? exchange = null,
        Func<int, int>? pickCandidatePort = null,
        Action<string>? onAttemptFailure = null)
    {
        var picker = pickCandidatePort ?? CreateCandidatePortPicker();
        var failures = new List<string>(MaxPortBindAttempts);
        for (var attempt = 1; ; attempt++)
        {
            var requestedPort = picker(attempt);
            var candidatePort = requestedPort;
            var stage = "tcp-probe";
            var family = "IPv4";
            var protocol = "TCP";
            try
            {
                ProbeFreePort(requestedPort, ref stage, ref family, ref protocol, ref candidatePort);

                stage = "resolver-start";
                family = "IPv4+IPv6";
                protocol = "UDP+TCP";
                var resolver = new DnsResolver(() => Table(), () => [IPAddress.Parse("192.0.2.1")], (_, _) => { },
                    NullLogger.Instance, port: candidatePort, exchange);
                resolver.Start(); // closes its sockets itself when it cannot start
                return resolver;
            }
            catch (SocketException ex)
            {
                var entry = $"StartOnAFreePort attempt {attempt}/{MaxPortBindAttempts} failed: "
                    + $"port={candidatePort} family={family} protocol={protocol} stage={stage} "
                    + $"error={ex.SocketErrorCode} ({ex.ErrorCode})";
                failures.Add(entry);
                onAttemptFailure?.Invoke(entry);
                _output.WriteLine(entry);
                if (attempt >= MaxPortBindAttempts)
                {
                    throw new InvalidOperationException(
                        $"StartOnAFreePort exhausted {MaxPortBindAttempts} attempts:{Environment.NewLine}"
                        + string.Join(Environment.NewLine, failures),
                        ex);
                }
            }
        }
    }

    private static void ProbeFreePort(
        int requestedPort,
        ref string stage,
        ref string family,
        ref string protocol,
        ref int candidatePort)
    {
        stage = "tcp-probe";
        family = "IPv4";
        protocol = "TCP";
        candidatePort = requestedPort;
        using var tcp4 = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp)
        {
            ExclusiveAddressUse = true,
        };
        tcp4.Bind(new IPEndPoint(IPAddress.Loopback, requestedPort));
        candidatePort = ((IPEndPoint)tcp4.LocalEndPoint!).Port;

        stage = "udp-probe";
        family = "IPv4";
        protocol = "UDP";
        using var udp4 = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp)
        {
            ExclusiveAddressUse = true,
        };
        udp4.Bind(new IPEndPoint(IPAddress.Loopback, candidatePort));

        if (Socket.OSSupportsIPv6)
        {
            try
            {
                stage = "tcp6-probe";
                family = "IPv6";
                protocol = "TCP";
                using var tcp6 = new Socket(AddressFamily.InterNetworkV6, SocketType.Stream, ProtocolType.Tcp)
                {
                    ExclusiveAddressUse = true,
                };
                tcp6.Bind(new IPEndPoint(IPAddress.IPv6Loopback, candidatePort));

                stage = "udp6-probe";
                family = "IPv6";
                protocol = "UDP";
                using var udp6 = new Socket(AddressFamily.InterNetworkV6, SocketType.Dgram, ProtocolType.Udp)
                {
                    ExclusiveAddressUse = true,
                };
                udp6.Bind(new IPEndPoint(IPAddress.IPv6Loopback, candidatePort));
            }
            catch (SocketException ex) when (ex.SocketErrorCode is SocketError.AddressNotAvailable
                or SocketError.AddressFamilyNotSupported)
            {
                // Mirrors DnsResolver.Start(): IPv6 is off on this machine; IPv4 probes succeeded.
            }
        }
    }

    private static int BandStart(int band) =>
        RetryPortRangeStart + (band * (RetryPortRangeEnd - RetryPortRangeStart)) / RetryPortBandCount;

    private static int BandEnd(int band) =>
        RetryPortRangeStart + ((band + 1) * (RetryPortRangeEnd - RetryPortRangeStart)) / RetryPortBandCount;

    private static int BandIndexOf(int port)
    {
        if (port < RetryPortRangeStart || port >= RetryPortRangeEnd)
        {
            return -1;
        }

        for (var band = 0; band < RetryPortBandCount; band++)
        {
            if (port >= BandStart(band) && port < BandEnd(band))
            {
                return band;
            }
        }

        return -1;
    }

    private static Func<int, int> CreateCandidatePortPicker(Random? rng = null)
    {
        var random = rng ?? Random.Shared;
        var bandOrder = new int[RetryPortBandCount];
        for (var i = 0; i < RetryPortBandCount; i++)
        {
            bandOrder[i] = i;
        }

        for (var i = RetryPortBandCount - 1; i > 0; i--)
        {
            var j = random.Next(i + 1);
            (bandOrder[i], bandOrder[j]) = (bandOrder[j], bandOrder[i]);
        }

        return attempt =>
        {
            if (attempt == 1)
            {
                return 0;
            }

            if (attempt < 1 || attempt > MaxPortBindAttempts)
            {
                throw new ArgumentOutOfRangeException(nameof(attempt), attempt,
                    $"Attempt must be between 1 and {MaxPortBindAttempts}.");
            }

            var band = bandOrder[attempt - 2];
            return random.Next(BandStart(band), BandEnd(band));
        };
    }

    // Mutants: request a non-zero port on attempt 1; return 0 or out-of-range ports on attempts 2..10; leave gaps between bands; reuse a band across retries; skip shuffling band order; share picker state across calls.
    [Fact]
    public void StartOnAFreePortDispersesRetryAttemptsAcrossNineBands()
    {
        Assert.Equal(RetryPortRangeStart, BandStart(0));
        Assert.Equal(RetryPortRangeEnd, BandEnd(RetryPortBandCount - 1));
        for (var band = 0; band < RetryPortBandCount; band++)
        {
            var expectedStart = 20_000 + (band * 25_000) / 9;
            var expectedEnd = 20_000 + ((band + 1) * 25_000) / 9;
            Assert.Equal(expectedStart, BandStart(band));
            Assert.Equal(expectedEnd, BandEnd(band));
            Assert.True(BandStart(band) < BandEnd(band));
            if (band > 0)
            {
                Assert.Equal(BandEnd(band - 1), BandStart(band));
            }
        }

        var pickerA = CreateCandidatePortPicker(new Random(12345));
        var pickerB = CreateCandidatePortPicker(new Random(67890));
        var defaultPicker = CreateCandidatePortPicker();

        Assert.Equal(0, pickerA(1));
        Assert.Equal(0, pickerB(1));
        Assert.Equal(0, defaultPicker(1));
        Assert.Throws<ArgumentOutOfRangeException>(() => { _ = pickerA(0); });
        Assert.Throws<ArgumentOutOfRangeException>(() => { _ = pickerA(MaxPortBindAttempts + 1); });

        var bandsA = new List<int>(RetryPortBandCount);
        var bandsB = new List<int>(RetryPortBandCount);
        var bandsDefault = new List<int>(RetryPortBandCount);
        for (var attempt = 2; attempt <= MaxPortBindAttempts; attempt++)
        {
            var portA = pickerA(attempt);
            var portB = pickerB(attempt);
            var portDefault = defaultPicker(attempt);

            Assert.InRange(portA, RetryPortRangeStart, RetryPortRangeEnd - 1);
            Assert.InRange(portB, RetryPortRangeStart, RetryPortRangeEnd - 1);
            Assert.InRange(portDefault, RetryPortRangeStart, RetryPortRangeEnd - 1);

            bandsA.Add(BandIndexOf(portA));
            bandsB.Add(BandIndexOf(portB));
            bandsDefault.Add(BandIndexOf(portDefault));
        }

        var expectedAllBands = Enumerable.Range(0, RetryPortBandCount).ToArray();
        var expectedDescending = Enumerable.Range(0, RetryPortBandCount)
            .Select(i => RetryPortBandCount - 1 - i)
            .ToArray();
        Assert.Equal(expectedAllBands, bandsA.OrderBy(b => b).ToArray());
        Assert.Equal(expectedAllBands, bandsB.OrderBy(b => b).ToArray());
        Assert.Equal(expectedAllBands, bandsDefault.OrderBy(b => b).ToArray());
        Assert.False(expectedAllBands.SequenceEqual(bandsA));
        Assert.False(expectedDescending.SequenceEqual(bandsA));
        Assert.False(bandsA.SequenceEqual(bandsB));
    }

    // Mutants: swallow the failed attempt without logging port/protocol/error; omit socket/native error code; stop after the first SocketException; reuse the occupied port.
    [Fact]
    public void StartOnAFreePortSkipsAnOccupiedTcpCandidateAndLogsTheFailure()
    {
        using var occupiedTcp = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp)
        {
            ExclusiveAddressUse = true,
        };
        occupiedTcp.Bind(new IPEndPoint(IPAddress.Loopback, 0));
        occupiedTcp.Listen(1);
        var occupiedPort = ((IPEndPoint)occupiedTcp.LocalEndPoint!).Port;

        var fallbackPicker = CreateCandidatePortPicker();
        var failures = new List<string>();
        using var resolver = StartOnAFreePort(
            pickCandidatePort: attempt => attempt == 1 ? occupiedPort : fallbackPicker(attempt),
            onAttemptFailure: failures.Add);

        Assert.NotEqual(occupiedPort, resolver.BoundPort);
        Assert.True(resolver.Probe(TimeSpan.FromSeconds(5)));
        Assert.NotEmpty(failures);
        Assert.Contains("attempt 1/10", failures[0]);
        Assert.Contains($"port={occupiedPort}", failures[0]);
        Assert.Contains("family=IPv4", failures[0]);
        Assert.Contains("protocol=TCP", failures[0]);
        Assert.Contains("stage=tcp-probe", failures[0]);
        Assert.Matches(@"error=[A-Za-z]+ \(\d+\)", failures[0]);
    }

    // Mutants: skip the UDP availability probe; omit UDP protocol/stage or socket/native error code from the failure log.
    [Fact]
    public void StartOnAFreePortSkipsAUdpOccupiedCandidate()
    {
        var setupPicker = CreateCandidatePortPicker();
        Socket? occupiedUdp = null;
        var occupiedPort = 0;
        for (var attempt = 1; attempt <= MaxPortBindAttempts; attempt++)
        {
            var stage = "";
            var family = "";
            var protocol = "";
            var candidate = 0;
            try
            {
                ProbeFreePort(setupPicker(attempt), ref stage, ref family, ref protocol, ref candidate);
                var udp = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp)
                {
                    ExclusiveAddressUse = true,
                };
                try
                {
                    udp.Bind(new IPEndPoint(IPAddress.Loopback, candidate));
                    occupiedUdp = udp;
                    occupiedPort = candidate;
                    break;
                }
                catch (SocketException)
                {
                    udp.Dispose();
                }
            }
            catch (SocketException)
            {
            }
        }
        Assert.NotNull(occupiedUdp);
        using var occupiedUdpGuard = occupiedUdp;

        var fallbackPicker = CreateCandidatePortPicker();
        var failures = new List<string>();
        using var resolver = StartOnAFreePort(
            pickCandidatePort: attempt => attempt == 1 ? occupiedPort : fallbackPicker(attempt),
            onAttemptFailure: failures.Add);

        Assert.NotEqual(occupiedPort, resolver.BoundPort);
        Assert.True(resolver.Probe(TimeSpan.FromSeconds(5)));
        Assert.NotEmpty(failures);
        Assert.Contains("attempt 1/10", failures[0]);
        Assert.Contains($"port={occupiedPort}", failures[0]);
        Assert.Contains("family=IPv4", failures[0]);
        Assert.Contains("protocol=UDP", failures[0]);
        Assert.Contains("stage=udp-probe", failures[0]);
        Assert.Matches(@"error=[A-Za-z]+ \(\d+\)", failures[0]);
    }

    // Mutants: change attempt cutoff to 9 or 11; ask candidate callback for attempt 11; emit empty error= or drop the underlying SocketException/codes.
    [Fact]
    public void StartOnAFreePortFailsAfterTenOccupiedCandidatesWithFullLog()
    {
        using var occupiedTcp = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp)
        {
            ExclusiveAddressUse = true,
        };
        occupiedTcp.Bind(new IPEndPoint(IPAddress.Loopback, 0));
        occupiedTcp.Listen(1);
        var occupiedPort = ((IPEndPoint)occupiedTcp.LocalEndPoint!).Port;

        var failures = new List<string>();
        var ex = Assert.Throws<InvalidOperationException>(() => StartOnAFreePort(
            pickCandidatePort: attempt =>
            {
                Assert.InRange(attempt, 1, 10);
                return occupiedPort;
            },
            onAttemptFailure: failures.Add));

        Assert.Equal(10, failures.Count);
        var inner = Assert.IsType<SocketException>(ex.InnerException);
        Assert.NotEqual(SocketError.Success, inner.SocketErrorCode);
        Assert.NotEqual(0, inner.ErrorCode);
        for (var attempt = 1; attempt <= 10; attempt++)
        {
            var entry = failures[attempt - 1];
            Assert.Contains($"attempt {attempt}/10", entry);
            Assert.Contains($"port={occupiedPort}", entry);
            Assert.Contains("family=IPv4", entry);
            Assert.Contains("protocol=TCP", entry);
            Assert.Contains("stage=tcp-probe", entry);
            Assert.Matches(@"error=[A-Za-z]+ \(\d+\)", entry);
            Assert.Contains(entry, ex.Message);
        }
        Assert.Contains($"error={inner.SocketErrorCode} ({inner.ErrorCode})", failures[^1]);
    }

    // The real sockets on a free port. Mutants: listen on every network; answer only one of UDP and TCP.
    [Fact]
    public async Task TheResolverAnswersOnThisComputerOverUdpAndTcp()
    {
        using var resolver = StartOnAFreePort();
        Assert.True(resolver.Probe(TimeSpan.FromSeconds(5)));

        using var tcp = new TcpClient();
        await tcp.ConnectAsync(IPAddress.Loopback, resolver.BoundPort);
        var query = DnsMessage.Query(7, "bad.example", DnsMessage.TypeA);
        await tcp.GetStream().WriteAsync(new byte[] { 0, (byte)query.Length }.Concat(query).ToArray());
        var header = new byte[2];
        await tcp.GetStream().ReadExactlyAsync(header);
        var answer = new byte[header[0] << 8 | header[1]];
        await tcp.GetStream().ReadExactlyAsync(answer);
        Assert.Equal(new byte[4], Assert.Single(DnsMessage.Addresses(answer, DnsMessage.TypeA)));

        // A second copy cannot take the port, and that is an error, not a silent start.
        // The log names the program. Mutant: say only that the port is taken.
        var log = new WebFilterSettingsTests.Lines();
        using var second = new DnsResolver(() => Table(), () => [], (_, _) => { }, log, resolver.BoundPort);
        Assert.ThrowsAny<SocketException>(second.Start);
        Assert.Contains($"({Environment.ProcessId})", Assert.Single(log.All));
        resolver.Dispose();
        Assert.False(resolver.Probe(TimeSpan.FromMilliseconds(300)));
    }

    // The resolver never answers here: nothing listens for it. Mutants: open the computer because another program uses the
    // whole processor; stay closed although there was time; stay closed for a resolver that hangs in a loop of its own.
    [Theory]
    [InlineData(0.0, 0.0, true)]
    [InlineData(0.5, 0.0, false)]
    [InlineData(0.0, 1.0, false)]
    public void AMissingAnswerCountsOnlyWhenTheResolverHadItsTurn(double idle, double own, bool alive)
    {
        using var silent = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
        silent.Bind(new IPEndPoint(IPAddress.Loopback, 0));
        var watch = System.Diagnostics.Stopwatch.StartNew();
        using var resolver = new DnsResolver(() => Table(), () => [], (_, _) => { }, NullLogger.Instance, processor: () =>
            (watch.Elapsed * Environment.ProcessorCount * idle, watch.Elapsed * own));
        Assert.Equal(alive, resolver.ProbeAt(((IPEndPoint)silent.LocalEndPoint!).Port, TimeSpan.FromMilliseconds(600)));
    }

    private static async Task<byte[]?> AskOverUdp(DnsResolver resolver, string name, int milliseconds = 2000)
    {
        using var udp = new UdpClient();
        udp.Connect(IPAddress.Loopback, resolver.BoundPort);
        await udp.SendAsync(DnsMessage.Query(9, name, DnsMessage.TypeA));
        using var timeout = new CancellationTokenSource(milliseconds);
        try
        {
            return (await udp.ReceiveAsync(timeout.Token)).Buffer;
        }
        catch (OperationCanceledException)
        {
            return null;
        }
    }

    // Mutants: let the resolver's own check, or a name that is decided here, wait for a place; queue questions without
    // end; keep a place after the answer; give OSRA's own server no place of its own.
    [Fact]
    public async Task QuestionsThatNobodyAnswersDoNotStopTheFilter()
    {
        var answer = new TaskCompletionSource();
        var waiting = 0;
        using var resolver = StartOnAFreePort(async (query, _, _, _) =>
        {
            Interlocked.Increment(ref waiting);
            await answer.Task;
            return AnswerFor(query, Real);
        });
        using var flood = new UdpClient();
        flood.Connect(IPAddress.Loopback, resolver.BoundPort);
        for (var i = 0; i < 400; i++) await flood.SendAsync(DnsMessage.Query(i, $"slow{i}.example", DnsMessage.TypeA));
        Assert.True(resolver.Probe(TimeSpan.FromSeconds(5)));
        Assert.Equal(256, waiting);
        Assert.Equal(new byte[4], Assert.Single(DnsMessage.Addresses((await AskOverUdp(resolver, "bad.example"))!, DnsMessage.TypeA)));
        Assert.Null(await AskOverUdp(resolver, "api.osratech.com", 300)); // it waits for the server, as the count shows
        Assert.Equal(257, waiting);

        answer.SetResult();
        byte[]? open = null;
        for (var i = 0; i < 10 && open is null; i++) open = await AskOverUdp(resolver, "other.example", 500);
        Assert.NotNull(open);
    }

    // Mutants: no limit of its own for TCP; keep a refused connection waiting.
    [Fact]
    public async Task ManyOpenConnectionsDoNotStopTheFilter()
    {
        using var resolver = StartOnAFreePort((_, _, _, _) => Task.FromResult<byte[]?>(null));
        var clients = new List<TcpClient>();
        try
        {
            for (var i = 0; i < 300; i++)
            {
                var client = new TcpClient();
                clients.Add(client);
                await client.ConnectAsync(IPAddress.Loopback, resolver.BoundPort);
            }
            Assert.True(resolver.Probe(TimeSpan.FromSeconds(5)));
            Assert.NotNull(await AskOverUdp(resolver, "bad.example"));
            Assert.NotNull(await AskOverUdp(resolver, "other.example"));

            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
            try
            {
                Assert.Equal(0, await clients[^1].GetStream().ReadAsync(new byte[1], timeout.Token));
            }
            catch (IOException)
            {
                // Closed with a reset: refused as well.
            }
        }
        finally
        {
            foreach (var client in clients) client.Dispose();
        }
    }

    // Mutant: a buffer smaller than the largest message, so that each one is an error and a pause of 50 ms.
    [Fact]
    public async Task OversizedMessagesDoNotSlowTheFilterDown()
    {
        using var resolver = StartOnAFreePort();
        using var flood = new UdpClient();
        flood.Connect(IPAddress.Loopback, resolver.BoundPort);
        for (var i = 0; i < 100; i++) await flood.SendAsync(new byte[9000]);
        Assert.True(resolver.Probe(TimeSpan.FromSeconds(1)));
        Assert.NotNull(await AskOverUdp(resolver, "bad.example", 500));
    }
}
