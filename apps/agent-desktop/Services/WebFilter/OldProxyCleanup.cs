using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace FamilyShield.Agent.Services;

/// <summary>
/// Removes what the first web filter left behind (#624): its per-account proxy setting and its root certificate.
/// Both are recognised exactly. A proxy or a certificate that is not OSRA's is never touched.
/// It covers the accounts whose registry is loaded, so the service repeats it for people who sign in later.
/// </summary>
internal sealed class OldProxyCleanup(IMachineRegistry registry, ILogger log, string? certificateFile = null)
{
    internal const string OldProxy = "127.0.0.1:8877";
    private const string Internet = @"Software\Microsoft\Windows\CurrentVersion\Internet Settings";
    private const string UserRoots = @"Software\Microsoft\SystemCertificates\Root\Certificates";
    private const string MachineRoots = @"HKLM\SOFTWARE\Microsoft\SystemCertificates\ROOT\Certificates";
    internal const string LegacyRootSubject = "CN=FamilyShield Test Root";
    private static readonly string[] OldSubjects = ["CN=OSRA Test Root", LegacyRootSubject];

    public void Run()
    {
        foreach (var sid in registry.SubKeys("HKU"))
        {
            if (sid.EndsWith("_Classes", StringComparison.OrdinalIgnoreCase)) continue;
            Try(() => ClearProxy($@"HKU\{sid}\{Internet}"));
            Try(() => RemoveCertificates($@"HKU\{sid}\{UserRoots}"));
        }
        Try(() => RemoveCertificates(MachineRoots));
        // The service's own file with the old private key. A file in a child's folder is not opened by SYSTEM.
        Try(() => File.Delete(certificateFile ?? Path.Combine(DataFolder.DefaultPath, "rootCert.pfx")));
    }

    private void ClearProxy(string path)
    {
        if (registry.Get(path, "ProxyServer") is string server
            && string.Equals(server.Trim(), OldProxy, StringComparison.OrdinalIgnoreCase))
        {
            registry.Set(path, "ProxyEnable", 0);
            registry.Delete(path, "ProxyServer");
        }
        // Windows keeps a second copy in these two values and rebuilds them when they are missing.
        foreach (var name in new[] { "DefaultConnectionSettings", "SavedLegacySettings" })
        {
            if (registry.Get($@"{path}\Connections", name) is byte[] blob
                && blob.AsSpan().IndexOf(Encoding.ASCII.GetBytes(OldProxy)) >= 0)
                registry.Delete($@"{path}\Connections", name);
        }
    }

    private void RemoveCertificates(string path)
    {
        foreach (var thumbprint in registry.SubKeys(path))
        {
            if (registry.Get($@"{path}\{thumbprint}", "Blob") is not byte[] blob || Subject(blob) is not { } subject) continue;
            if (!OldSubjects.Contains(subject, StringComparer.Ordinal)) continue;
            registry.DeleteKey($@"{path}\{thumbprint}");
            log.LogInformation("Removed the old web filter's root certificate");
        }
    }

    /// <summary>The stored form is a row of (id, 1, length, bytes); id 32 holds the certificate.</summary>
    internal static string? Subject(byte[] blob)
    {
        for (long p = 0; p + 12 <= blob.Length;)
        {
            var id = BitConverter.ToUInt32(blob, (int)p);
            var length = BitConverter.ToUInt32(blob, (int)p + 8);
            p += 12;
            if (p + length > blob.Length) return null;
            if (id == 32)
            {
                try
                {
                    using var certificate = new X509Certificate2(blob.AsSpan((int)p, (int)length));
                    return certificate.Subject;
                }
                catch (System.Security.Cryptography.CryptographicException)
                {
                    return null;
                }
            }
            p += length;
        }
        return null;
    }

    private void Try(Action action)
    {
        try
        {
            action();
        }
        catch (Exception ex)
        {
            log.LogWarning("One old web filter setting could not be removed: {Error}", ex.Message);
        }
    }
}
