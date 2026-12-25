using System.Collections.Concurrent;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging;
using Titanium.Web.Proxy;
using Titanium.Web.Proxy.Models;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #2024: the web filter during a pause of the family's plan, through a real proxy on this computer's own address. No
/// certificate is installed, the system's proxy settings are not touched and nothing leaves the computer.
/// Not covered: a real browser, and a service that is killed instead of stopped; those are rows on a computer.
/// </summary>
public sealed class ServicePauseProxyTests : IDisposable
{
    private readonly string _dir = Path.Combine(Path.GetTempPath(), "familyshield-tests", Guid.NewGuid().ToString("N"));
    private readonly LocalRuleStore _store;
    private readonly Lines _log = new();
    private readonly Alerts _api;
    private readonly WebFilterProxy _filter;
    private readonly X509Certificate2 _site = Certificate("localhost");
    // Signs in memory only. The agent's own root, loaded from its file, has a key that the proxy cannot read.
    private readonly X509Certificate2 _root = SelfSigned("OSRA pause test", authority: true);
    private readonly TcpListener _server = new(IPAddress.Loopback, 0);
    private int _version;

    public ServicePauseProxyTests()
    {
        var config = new AgentConfig { ChildId = "child-1", DeviceId = "device-1", DeviceJwt = "test-token" };
        _store = new LocalRuleStore(Microsoft.Extensions.Logging.Abstractions.NullLogger<LocalRuleStore>.Instance,
            Path.Combine(_dir, "agent.db"), Path.Combine(_dir, "status.json"));
        _api = new Alerts(config);
        _filter = new WebFilterProxy(_log, _store, _api, config);
        _server.Start();
    }

    private void Plan(string service) => _store.Sync(new RuleSetDto { Service = service, ServiceVersion = ++_version });

    // Mutants: always decrypt; never decrypt again after the pause; decrypt after it although the parent had it off.
    [Fact]
    public async Task ABrowserGetsTheSitesOwnCertificateDuringAPause()
    {
        _ = ServeAsync(async stream =>
        {
            using var tls = new SslStream(stream);
            await tls.AuthenticateAsServerAsync(_site);
            await tls.ReadAsync(new byte[1]);
        });

        using (var proxy = Start(decryptSsl: true, out var port))
        {
            Assert.Equal(_root.Subject, await IssuerSeenThrough(port));
            Plan("paused");
            Assert.Equal(_site.Subject, await IssuerSeenThrough(port));
            Plan("running");
            Assert.Equal(_root.Subject, await IssuerSeenThrough(port));
            proxy.Stop();
        }

        using var plain = Start(decryptSsl: false, out var plainPort);
        Plan("paused");
        Assert.Equal(_site.Subject, await IssuerSeenThrough(plainPort));
        Plan("running");
        Assert.Equal(_site.Subject, await IssuerSeenThrough(plainPort));
        plain.Stop();
    }

    // Mutant: drop the check at the top of OnBeforeRequest.
    [Fact]
    public async Task ASearchIsNeitherReadNorLoggedDuringAPause()
    {
        _ = ServeAsync(async stream =>
        {
            await HeaderAsync(stream);
            await stream.WriteAsync("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"u8.ToArray());
        });
        using var proxy = Start(decryptSsl: false, out var port);
        proxy.UpStreamHttpProxy = new ExternalProxy("127.0.0.1", ((IPEndPoint)_server.LocalEndpoint).Port);

        Plan("paused");
        Assert.Contains("200", await Search(port, "during"));
        Assert.DoesNotContain(_log.All, line => line.Contains("during"));
        Assert.Empty(_store.GetUnuploadedTelemetry().Urls);

        Plan("running");
        Assert.Contains("200", await Search(port, "after"));
        Assert.Contains(_log.All, line => line.Contains("after"));
        Assert.Single(_store.GetUnuploadedTelemetry().Urls);
        proxy.Stop();
    }

    // Mutant: drop the ServicePaused return.
    [Fact]
    public void AFilterThatCannotStartRaisesNoAlertDuringAPause()
    {
        Plan("paused");
        _filter.RaiseProxyFailedAlert();
        Assert.Empty(_api.Posted);
        Plan("running");
        _filter.RaiseProxyFailedAlert();
        Assert.Equal("tamper", Assert.Single(_api.Posted).Category);
    }

    private ProxyServer Start(bool decryptSsl, out int port)
    {
        var proxy = new ProxyServer(userTrustRootCertificate: false, machineTrustRootCertificate: false, trustRootCertificateAsAdmin: false);
        proxy.ExceptionFunc = ex => _log.All.Enqueue($"proxy: {ex}");
        proxy.CertificateManager.RootCertificate = _root;
        proxy.ServerCertificateValidationCallback += (_, e) =>
        {
            e.IsValid = true;
            return Task.CompletedTask;
        };
        var endPoint = _filter.Attach(proxy, 0, decryptSsl);
        proxy.Start();
        port = endPoint.Port;
        return proxy;
    }

    private async Task ServeAsync(Func<NetworkStream, Task> answer)
    {
        while (true)
        {
            TcpClient client;
            try { client = await _server.AcceptTcpClientAsync(); }
            catch (Exception) { return; }
            _ = Task.Run(async () =>
            {
                using (client)
                {
                    try { await answer(client.GetStream()); }
                    catch (Exception) { /* the other side closed */ }
                }
            });
        }
    }

    private async Task<string> IssuerSeenThrough(int port)
    {
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        using var client = new TcpClient();
        await client.ConnectAsync(IPAddress.Loopback, port, limit.Token);
        var stream = client.GetStream();
        var site = $"localhost:{((IPEndPoint)_server.LocalEndpoint).Port}";
        await stream.WriteAsync(Encoding.ASCII.GetBytes($"CONNECT {site} HTTP/1.1\r\nHost: {site}\r\n\r\n"), limit.Token);
        Assert.Contains("200", await HeaderAsync(stream, limit.Token));
        using var tls = new SslStream(stream);
        try
        {
            await tls.AuthenticateAsClientAsync(new SslClientAuthenticationOptions
            {
                TargetHost = "localhost",
                RemoteCertificateValidationCallback = (_, _, _, _) => true,
            }, limit.Token);
        }
        catch (IOException ex)
        {
            throw new InvalidOperationException("No TLS through the proxy. " + string.Join("\n", _log.All), ex);
        }
        return tls.RemoteCertificate!.Issuer;
    }

    private static async Task<string> Search(int port, string word)
    {
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        using var client = new TcpClient();
        await client.ConnectAsync(IPAddress.Loopback, port, limit.Token);
        var stream = client.GetStream();
        await stream.WriteAsync(Encoding.ASCII.GetBytes(
            $"GET http://www.google.com/search?q={word} HTTP/1.1\r\nHost: www.google.com\r\nConnection: close\r\n\r\n"), limit.Token);
        return await HeaderAsync(stream, limit.Token);
    }

    private static async Task<string> HeaderAsync(Stream stream, CancellationToken ct = default)
    {
        var text = new StringBuilder();
        var one = new byte[1];
        while (!text.ToString().EndsWith("\r\n\r\n", StringComparison.Ordinal) && await stream.ReadAsync(one, ct) > 0)
            text.Append((char)one[0]);
        return text.ToString();
    }

    private static X509Certificate2 SelfSigned(string name, bool authority)
    {
        using var rsa = RSA.Create(2048);
        var request = new CertificateRequest($"CN={name}", rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        request.CertificateExtensions.Add(new X509BasicConstraintsExtension(authority, false, 0, true));
        request.CertificateExtensions.Add(new X509SubjectKeyIdentifierExtension(request.PublicKey, false));
        return request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddDays(1));
    }

    private static X509Certificate2 Certificate(string name)
    {
        using var made = SelfSigned(name, authority: false);
        // Windows cannot serve TLS with a key that only lives in memory.
        return new X509Certificate2(made.Export(X509ContentType.Pfx), (string?)null, X509KeyStorageFlags.Exportable);
    }

    public void Dispose()
    {
        _server.Stop();
        _filter.Dispose();
        _store.Dispose();
        _site.Dispose();
        _root.Dispose();
        try { Directory.Delete(_dir, recursive: true); }
        catch (Exception) { /* temp cleanup is best-effort */ }
    }

    private sealed class Alerts(AgentConfig config) : ApiClient(new HttpClient { BaseAddress = new Uri("https://api.test.invalid") }, config)
    {
        public List<AlertDto> Posted { get; } = [];

        public override Task<bool> PostAlert(AlertDto alert, CancellationToken ct = default)
        {
            Posted.Add(alert);
            return Task.FromResult(true);
        }
    }

    private sealed class Lines : ILogger<WebFilterProxy>
    {
        public ConcurrentQueue<string> All { get; } = new();
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(LogLevel logLevel) => true;
        public void Log<TState>(LogLevel logLevel, EventId eventId, TState state, Exception? exception, Func<TState, Exception?, string> formatter) =>
            All.Enqueue(formatter(state, exception));
    }
}
