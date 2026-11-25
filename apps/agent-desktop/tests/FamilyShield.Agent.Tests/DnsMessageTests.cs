using System.Net;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

public sealed class DnsMessageTests
{
    [Fact]
    public void BuildQueryAndParseQuestionRoundTrip()
    {
        var packet = DnsMessage.BuildQuery(0x1234, "www.google.com", DnsMessage.TypeA);
        var q = DnsMessage.ParseQuestion(packet);

        Assert.NotNull(q);
        Assert.Equal((ushort)0x1234, q.Id);
        Assert.Equal("www.google.com", q.Name);
        Assert.Equal(DnsMessage.TypeA, q.Type);
        Assert.Equal(DnsMessage.ClassIn, q.Class);
    }

    [Fact]
    public void ParseQuestionRejectsShortResponsePointerAndTruncatedPackets()
    {
        Assert.Null(DnsMessage.ParseQuestion([1, 2, 3]));
        var response = DnsMessage.BuildQuery(1, "example.com", DnsMessage.TypeA);
        response[2] |= 0x80; // QR = 1 (response, not query)
        Assert.Null(DnsMessage.ParseQuestion(response));

        var truncated = DnsMessage.BuildQuery(1, "example.com", DnsMessage.TypeA)[..^2];
        Assert.Null(DnsMessage.ParseQuestion(truncated));

        var pointerPacket = new byte[18];
        pointerPacket[5] = 1; // qd = 1
        pointerPacket[12] = 0xC0;
        pointerPacket[13] = 0x0C;
        Assert.Null(DnsMessage.ParseQuestion(pointerPacket));
    }

    [Fact]
    public void BuildSinkProducesZeroAddressForAAndAaaaAndEmptyNoErrorForHttps()
    {
        var queryA = DnsMessage.BuildQuery(0x2222, "blocked.example", DnsMessage.TypeA);
        var qA = DnsMessage.ParseQuestion(queryA)!;
        var respA = DnsMessage.BuildSink(queryA, qA, ttl: 30);
        Assert.Equal(0, respA[3] & 0x0F); // NOERROR
        var addrsA = DnsMessage.ExtractAddresses(respA, DnsMessage.TypeA);
        Assert.Single(addrsA);
        Assert.Equal(IPAddress.Any.GetAddressBytes(), addrsA[0]);

        var queryAaaa = DnsMessage.BuildQuery(0x3333, "blocked.example", DnsMessage.TypeAaaa);
        var qAaaa = DnsMessage.ParseQuestion(queryAaaa)!;
        var respAaaa = DnsMessage.BuildSink(queryAaaa, qAaaa, ttl: 30);
        var addrsAaaa = DnsMessage.ExtractAddresses(respAaaa, DnsMessage.TypeAaaa);
        Assert.Single(addrsAaaa);
        Assert.Equal(IPAddress.IPv6Any.GetAddressBytes(), addrsAaaa[0]);

        var queryHttps = DnsMessage.BuildQuery(0x4444, "blocked.example", DnsMessage.TypeHttps);
        var qHttps = DnsMessage.ParseQuestion(queryHttps)!;
        var respHttps = DnsMessage.BuildSink(queryHttps, qHttps, ttl: 30);
        Assert.Equal(0, respHttps[3] & 0x0F); // NOERROR
        Assert.Equal(0, (respHttps[6] << 8) | respHttps[7]); // ANCOUNT = 0
    }

    [Fact]
    public void BuildNxDomainSetsRcode3AndZeroAnswers()
    {
        var query = DnsMessage.BuildQuery(0x5555, "paused.example", DnsMessage.TypeA);
        var q = DnsMessage.ParseQuestion(query)!;
        var resp = DnsMessage.BuildNxDomain(query, q);

        Assert.Equal(3, resp[3] & 0x0F); // NXDOMAIN
        Assert.Equal(0, (resp[6] << 8) | resp[7]);
    }

    [Fact]
    public void BuildRewriteIncludesCnameAndTargetAddressesAndSuppressesHttpsRr()
    {
        var targetIp = IPAddress.Parse("216.239.38.120").GetAddressBytes();
        var query = DnsMessage.BuildQuery(0x6666, "www.google.com", DnsMessage.TypeA);
        var q = DnsMessage.ParseQuestion(query)!;
        var resp = DnsMessage.BuildRewrite(query, q, "forcesafesearch.google.com", [targetIp], ttl: 60);

        Assert.Equal(0, resp[3] & 0x0F);
        Assert.Equal(2, (resp[6] << 8) | resp[7]); // CNAME + A
        var extracted = DnsMessage.ExtractAddresses(resp, DnsMessage.TypeA);
        Assert.Single(extracted);
        Assert.Equal(targetIp, extracted[0]);

        var httpsQuery = DnsMessage.BuildQuery(0x6667, "www.google.com", DnsMessage.TypeHttps);
        var httpsQ = DnsMessage.ParseQuestion(httpsQuery)!;
        var httpsResp = DnsMessage.BuildRewrite(httpsQuery, httpsQ, "forcesafesearch.google.com", [], ttl: 60);
        Assert.Equal(0, httpsResp[3] & 0x0F);
        Assert.Equal(0, (httpsResp[6] << 8) | httpsResp[7]);
    }
}
