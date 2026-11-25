using System.Net;
using System.Net.Sockets;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class LocalDnsServerLoopbackTests
{
    [Fact]
    public async Task UdpAndTcpResolverEnforcesForwardSinkRewritePauseAndApiExemption()
    {
        var config = new DnsFilterConfig
        {
            PausedInternet = false,
            SafeSearch = true,
            YoutubeMode = "strict",
            ExemptApiHost = "api.osratech.com",
            BlockedDomains = ["blocked.example"],
        };
        var upstream = new FakeUpstream(new Dictionary<string, byte[]>(StringComparer.OrdinalIgnoreCase)
        {
            ["example.com"] = IPAddress.Parse("93.184.216.34").GetAddressBytes(),
            ["forcesafesearch.google.com"] = IPAddress.Parse("216.239.38.120").GetAddressBytes(),
            ["restrict.youtube.com"] = IPAddress.Parse("216.239.38.120").GetAddressBytes(),
            ["api.osratech.com"] = IPAddress.Parse("18.192.10.20").GetAddressBytes(),
        });
        var decisions = new List<(string Name, DnsFilterDecision Decision)>();
        await using var server = new LocalDnsServer(
            new IPEndPoint(IPAddress.Loopback, 0),
            () => config,
            upstream,
            NullLogger<LocalDnsServer>.Instance,
            (name, decision) => { lock (decisions) decisions.Add((name, decision)); },
            enableTcp: true);

        server.Start();
        Assert.True(server.IsRunning);
        Assert.True(server.BoundPort > 0);

        // 1. Forward ordinary query over UDP
        var okResp = await QueryUdpAsync(server.BoundPort, DnsMessage.BuildQuery(1, "example.com", DnsMessage.TypeA));
        Assert.Equal(IPAddress.Parse("93.184.216.34").GetAddressBytes(), Assert.Single(DnsMessage.ExtractAddresses(okResp, DnsMessage.TypeA)));

        // 2. Sink blocked domain to 0.0.0.0 without touching upstream
        var blockedResp = await QueryUdpAsync(server.BoundPort, DnsMessage.BuildQuery(2, "sub.blocked.example", DnsMessage.TypeA));
        Assert.Equal(IPAddress.Any.GetAddressBytes(), Assert.Single(DnsMessage.ExtractAddresses(blockedResp, DnsMessage.TypeA)));
        Assert.DoesNotContain("sub.blocked.example", upstream.QueriedNames);

        // 3. Rewrite SafeSearch via CNAME + target A over TCP too
        var safeResp = await QueryTcpAsync(server.BoundPort, DnsMessage.BuildQuery(3, "www.google.com", DnsMessage.TypeA));
        Assert.Equal(IPAddress.Parse("216.239.38.120").GetAddressBytes(), Assert.Single(DnsMessage.ExtractAddresses(safeResp, DnsMessage.TypeA)));
        Assert.Contains("forcesafesearch.google.com", upstream.QueriedNames);

        // 4. Pause mode returns NXDOMAIN for ordinary hosts, but STILL forwards ExemptApiHost
        config = new DnsFilterConfig
        {
            PausedInternet = true,
            ExemptApiHost = "api.osratech.com",
        };
        var pausedResp = await QueryUdpAsync(server.BoundPort, DnsMessage.BuildQuery(4, "example.com", DnsMessage.TypeA));
        Assert.Equal(3, pausedResp[3] & 0x0F); // NXDOMAIN

        var apiResp = await QueryUdpAsync(server.BoundPort, DnsMessage.BuildQuery(5, "api.osratech.com", DnsMessage.TypeA));
        Assert.Equal(0, apiResp[3] & 0x0F);
        Assert.Equal(IPAddress.Parse("18.192.10.20").GetAddressBytes(), Assert.Single(DnsMessage.ExtractAddresses(apiResp, DnsMessage.TypeA)));

        await server.StopAsync();
        Assert.False(server.IsRunning);
        Assert.NotEmpty(decisions);
    }

    private static async Task<byte[]> QueryUdpAsync(int port, byte[] query)
    {
        using var client = new UdpClient();
        await client.SendAsync(query, query.Length, new IPEndPoint(IPAddress.Loopback, port));
        var result = await client.ReceiveAsync().WaitAsync(TimeSpan.FromSeconds(5));
        return result.Buffer;
    }

    private static async Task<byte[]> QueryTcpAsync(int port, byte[] query)
    {
        using var tcp = new TcpClient();
        await tcp.ConnectAsync(IPAddress.Loopback, port);
        await using var stream = tcp.GetStream();
        var framed = new byte[2 + query.Length];
        framed[0] = (byte)(query.Length >> 8);
        framed[1] = (byte)(query.Length & 0xFF);
        Buffer.BlockCopy(query, 0, framed, 2, query.Length);
        await stream.WriteAsync(framed);
        var lenBuf = new byte[2];
        await stream.ReadExactlyAsync(lenBuf);
        var len = (lenBuf[0] << 8) | lenBuf[1];
        var resp = new byte[len];
        await stream.ReadExactlyAsync(resp);
        return resp;
    }

    private sealed class FakeUpstream(Dictionary<string, byte[]> answers) : IUpstreamDnsClient
    {
        public List<string> QueriedNames { get; } = [];

        public Task<byte[]?> QueryAsync(byte[] query, CancellationToken cancellationToken = default)
        {
            var q = DnsMessage.ParseQuestion(query)!;
            lock (QueriedNames) QueriedNames.Add(q.Name);
            if (!answers.TryGetValue(q.Name, out var ip))
                return Task.FromResult<byte[]?>(DnsMessage.BuildNxDomain(query, q));
            var resp = DnsMessage.BuildRewrite(query, q, q.Name, [ip], ttl: 60);
            // Build a direct A answer instead of CNAME
            var direct = BuildDirectA(query, q, ip);
            return Task.FromResult<byte[]?>(direct);
        }

        private static byte[] BuildDirectA(byte[] query, DnsQuestion q, byte[] ip)
        {
            using var ms = new MemoryStream();
            ms.WriteByte((byte)(q.Id >> 8));
            ms.WriteByte((byte)(q.Id & 0xFF));
            ms.WriteByte(0x81);
            ms.WriteByte(0x80);
            ms.WriteByte(0); ms.WriteByte(1);
            ms.WriteByte(0); ms.WriteByte(1);
            ms.WriteByte(0); ms.WriteByte(0);
            ms.WriteByte(0); ms.WriteByte(0);
            ms.Write(query, 12, q.QuestionEnd - 12);
            ms.WriteByte(0xC0); ms.WriteByte(12);
            ms.WriteByte(0); ms.WriteByte(1);
            ms.WriteByte(0); ms.WriteByte(1);
            ms.WriteByte(0); ms.WriteByte(0); ms.WriteByte(0); ms.WriteByte(60);
            ms.WriteByte(0); ms.WriteByte(4);
            ms.Write(ip, 0, 4);
            return ms.ToArray();
        }
    }
}
