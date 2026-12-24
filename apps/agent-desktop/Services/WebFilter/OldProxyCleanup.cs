using System.Formats.Asn1;
using System.Security.Cryptography;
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

    /// <summary>No real account comes near this. One with more is left alone, so it cannot keep the service busy.</summary>
    internal const int MostCertificates = 2000;

    private int _skipped, _failed;
    private string _lastError = "", _reported = "";

    public void Run()
    {
        (_skipped, _failed, _lastError) = (0, 0, "");
        foreach (var sid in registry.SubKeys("HKU"))
        {
            if (sid.EndsWith("_Classes", StringComparison.OrdinalIgnoreCase)) continue;
            Try(() => ClearProxy($@"HKU\{sid}\{Internet}"));
            Try(() => RemoveCertificates($@"HKU\{sid}\{UserRoots}"));
        }
        Try(() => RemoveCertificates(MachineRoots));
        // The service's own file with the old private key. A file in a child's folder is not opened by SYSTEM.
        Try(() => File.Delete(certificateFile ?? Path.Combine(DataFolder.DefaultPath, "rootCert.pfx")));
        Report();
    }

    /// <summary>It runs every minute, so it says the same thing only once until the service starts again.</summary>
    private void Report()
    {
        var now = $"{_skipped}|{_failed}|{_lastError}";
        if (now == _reported) return;
        _reported = now;
        if (_skipped > 0)
            log.LogWarning("{Count} accounts were skipped in the certificate clean-up: more than {Most} entries", _skipped, MostCertificates);
        if (_failed > 0)
            log.LogWarning("{Count} certificate entries could not be read or removed ({Error})", _failed, _lastError);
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
        if (registry.SubKeyCount(path) > MostCertificates)
        {
            _skipped++;
            return;
        }
        foreach (var thumbprint in registry.SubKeys(path))
        {
            try
            {
                if (registry.Get($@"{path}\{thumbprint}", "Blob") is not byte[] blob || Subject(blob) is not { } subject) continue;
                if (!OldSubjects.Contains(subject, StringComparer.Ordinal)) continue;
                registry.DeleteKey($@"{path}\{thumbprint}");
                log.LogInformation("Removed the old web filter's root certificate");
            }
            catch (Exception ex)
            {
                _failed++; // the next one may still work
                _lastError = ex.GetType().Name;
            }
        }
    }

    /// <summary>The stored form is a row of (id, 1, length, bytes); id 32 holds the certificate. Only the
    /// name is read out of it. Windows' own reader would also open other files here, such as one with a private key.</summary>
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
                    var fields = new AsnReader(blob.AsMemory((int)p, (int)length), AsnEncodingRules.DER).ReadSequence().ReadSequence();
                    if (fields.PeekTag().TagClass == TagClass.ContextSpecific) fields.ReadEncodedValue(); // version
                    fields.ReadIntegerBytes(); // serial number
                    fields.ReadSequence(); // signature algorithm
                    fields.ReadSequence(); // issuer
                    fields.ReadSequence(); // validity
                    return new X500DistinguishedName(fields.ReadEncodedValue().Span).Name;
                }
                catch (Exception ex) when (ex is AsnContentException or CryptographicException)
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
