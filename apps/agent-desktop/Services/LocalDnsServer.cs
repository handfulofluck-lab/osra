using System.Net;

namespace FamilyShield.Agent.Services;

public interface IUpstreamDnsClient
{
    Task<byte[]?> QueryAsync(byte[] query, CancellationToken cancellationToken = default);
}

public sealed class LocalDnsServer : IAsyncDisposable
{
    public LocalDnsServer(
        IPEndPoint bindEndPoint,
        Func<DnsFilterConfig> configProvider,
        IUpstreamDnsClient upstream,
        ILogger<LocalDnsServer> log,
        Action<string, DnsFilterDecision>? onDecision = null,
        bool enableTcp = true)
    {
    }

    public int BoundPort => throw new NotImplementedException();
    public bool IsRunning => false;

    public void Start() => throw new NotImplementedException();
    public Task StopAsync() => throw new NotImplementedException();
    public ValueTask DisposeAsync() => ValueTask.CompletedTask;
}
