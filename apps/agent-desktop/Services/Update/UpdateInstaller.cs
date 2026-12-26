using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace FamilyShield.Agent.Services.Update;

/// <summary>The real environment of the updater: https to osratech.com, WinVerifyTrust, the MSI's own properties, msiexec.</summary>
public static class UpdateInstaller
{
    private const int ManifestLimit = 64 * 1024;
    private const int SignatureLimit = 4096;

    public static UpdateEnvironment Create(UpdateChannel channel, int runningBuild, FileUpdateStore store,
        Action<string> log, HttpClient? http = null)
    {
        http ??= CreateHttpClient();
        return new UpdateEnvironment(
            channel,
            runningBuild,
            store,
            () => DateTimeOffset.UtcNow,
            ct => FetchAsync(http, channel, ct),
            (manifest, path, ct) => DownloadAsync(http, manifest, path, ct),
            (manifest, path, _) => Task.FromResult(Inspect(channel, manifest, path)),
            (_, path, closed, _) => InstallAsync(path, closed),
            log)
        {
            WindowsTooOld = WindowsSupport.ThisComputerIsTooOld,
            InstalledProgramBuilds = () => InstalledProgramBuildsIn(AppContext.BaseDirectory),
        };
    }

    public static HttpClient CreateHttpClient()
    {
        var handler = new SocketsHttpHandler
        {
            AllowAutoRedirect = false,
            UseCookies = false,
            ConnectTimeout = TimeSpan.FromSeconds(15),
        };
        return new HttpClient(handler) { Timeout = Timeout.InfiniteTimeSpan };
    }

    public static async Task<(byte[] Json, byte[] Signature)?> FetchAsync(HttpClient http, UpdateChannel channel,
        CancellationToken cancellationToken)
    {
        try
        {
            using var manifestCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            manifestCts.CancelAfter(TimeSpan.FromSeconds(30));
            var json = await GetLimited(http, channel.ManifestUrl, ManifestLimit, manifestCts.Token);
            if (json is null) return null;
            var signatureText = await GetLimited(http, channel.SignatureUrl, SignatureLimit, manifestCts.Token);
            if (signatureText is null) return null;
            var signature = Convert.FromBase64String(Encoding.UTF8.GetString(signatureText).Trim());
            return (json, signature);
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException or FormatException or OperationCanceledException)
        {
            if (ex is OperationCanceledException && cancellationToken.IsCancellationRequested) throw;
            return null;
        }
    }

    private static async Task<byte[]?> GetLimited(HttpClient http, Uri url, int limit, CancellationToken cancellationToken)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, url);
        using var response = await http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellationToken);
        if (!response.IsSuccessStatusCode) return null;
        if (response.Content.Headers.ContentLength is { } length && length > limit) return null;
        await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken);
        using var buffer = new MemoryStream();
        var chunk = new byte[8192];
        int read;
        while ((read = await stream.ReadAsync(chunk, cancellationToken)) > 0)
        {
            if (buffer.Length + read > limit) return null;
            buffer.Write(chunk, 0, read);
        }
        return buffer.ToArray();
    }

    /// <summary>The SHA-256 is computed while the same bytes are written, and only a file that matches size and hash is kept.</summary>
    public static async Task<UpdateProblem?> DownloadAsync(HttpClient http, UpdateManifest manifest, string path,
        CancellationToken cancellationToken)
    {
        var temporary = path + ".part";
        try
        {
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            cts.CancelAfter(TimeSpan.FromMinutes(15));
            using var request = new HttpRequestMessage(HttpMethod.Get, new Uri(manifest.Url));
            using var response = await http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cts.Token);
            if (!response.IsSuccessStatusCode) return UpdateProblem.Download;
            if (response.Content.Headers.ContentLength is { } length && length != manifest.Size) return UpdateProblem.BadHash;
            await using var input = await response.Content.ReadAsStreamAsync(cts.Token);
            File.Delete(temporary);
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            long total = 0;
            await using (var output = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None,
                             81920, FileOptions.SequentialScan))
            {
                var chunk = new byte[81920];
                int read;
                while ((read = await input.ReadAsync(chunk, cts.Token)) > 0)
                {
                    total += read;
                    if (total > manifest.Size) return UpdateProblem.BadHash;
                    hash.AppendData(chunk, 0, read);
                    await output.WriteAsync(chunk.AsMemory(0, read), cts.Token);
                }
                await output.FlushAsync(cts.Token);
            }
            var digest = Convert.ToHexString(hash.GetHashAndReset()).ToLowerInvariant();
            if (total != manifest.Size || digest != manifest.Sha256)
            {
                File.Delete(temporary);
                return UpdateProblem.BadHash;
            }
            File.Move(temporary, path, overwrite: true);
            return null;
        }
        catch (Exception ex) when (ex is HttpRequestException or IOException or UnauthorizedAccessException or OperationCanceledException)
        {
            if (ex is OperationCanceledException && cancellationToken.IsCancellationRequested) throw;
            TryDelete(temporary);
            return UpdateProblem.Download;
        }
    }

    /// <summary>Size, hash, Authenticode signer in our list, and the MSI's own name and version. Nil when all hold.</summary>
    public static UpdateProblem? Inspect(UpdateChannel channel, UpdateManifest manifest, string path)
    {
        try
        {
            var file = new FileInfo(path);
            if (!file.Exists) return UpdateProblem.BadHash;
            if (file.Length != manifest.Size) return UpdateProblem.BadHash;
            using (var stream = File.OpenRead(path))
            {
                var digest = Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant();
                if (digest != manifest.Sha256) return UpdateProblem.BadHash;
            }
            var signer = Authenticode.SignerThumbprintSha256(path);
            if (signer is null) return UpdateProblem.WrongSigner;
            if (!channel.SignerThumbprints.Any(allowed => string.Equals(allowed, signer, StringComparison.OrdinalIgnoreCase)))
                return UpdateProblem.WrongSigner;
            var (name, version) = MsiPackage.ReadProduct(path);
            if (name != UpdateChannel.Identifier || version != manifest.Version) return UpdateProblem.WrongPackage;
            return null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or CryptographicException)
        {
            return UpdateProblem.WrongPackage;
        }
    }

    public static Task<InstallOutcome> InstallAsync(string path, Func<bool>? closed = null) =>
        InstallAsync(path, serviceExe: Environment.ProcessPath, closeTray: CloseTrayAsync, runMsi: RunMsiAsync, closed);

    /// <summary>
    /// One update (#626, #624): asks the installed service program to close the tray for everybody signed in — the same
    /// way the installer and a removal do (<c>OSRA.Service.exe --close-tray</c>, #2304), no closing step of its own —
    /// then runs the MSI quietly. #241: once more right before the installer starts (after the tray is closed, before
    /// msiexec): a Lock can have arrived between the two questions, so the service is asked again; closed means nothing
    /// is started (<see cref="InstallOutcome.Closed"/>) and no try is used. The first question was asked before this call.
    /// </summary>
    internal static async Task<InstallOutcome> InstallAsync(string path, string? serviceExe, Func<string, Task> closeTray,
        Func<string, Task<InstallOutcome>> runMsi, Func<bool>? closed = null)
    {
        if (!string.IsNullOrEmpty(serviceExe)) await closeTray(serviceExe);
        if (IsClosed(closed)) return InstallOutcome.Closed;
        return await runMsi(path);
    }

    /// <summary>#241: an answer that cannot be read counts as closed.</summary>
    internal static bool IsClosed(Func<bool>? closed)
    {
        if (closed is null) return false;
        try
        {
            return closed();
        }
        catch (Exception)
        {
            return true;
        }
    }

    /// <summary>
    /// msiexec's exit code as an outcome (#626): 0 installed; 3010 installed, a file waits for the restart — not
    /// "installed" to the parent yet; anything else failed.
    /// </summary>
    internal static InstallOutcome OutcomeForExitCode(int exitCode) => exitCode switch
    {
        0 => InstallOutcome.Installed,
        3010 => InstallOutcome.RebootRequired,
        _ => InstallOutcome.Failed,
    };

    /// <summary>
    /// The builds (fourth version number) of the installed files OSRA.exe and OSRA.Service.exe beside the service, read
    /// from their FileVersion (both carry the build of Directory.Build.props, #626 lead 8087955081). 0 for a file that
    /// is missing or whose version cannot be read — it never counts as the new build.
    /// </summary>
    internal static (int TrayExe, int ServiceExe) InstalledProgramBuildsIn(string directory) =>
        (ExeFileBuild(Path.Combine(directory, "OSRA.exe")), ExeFileBuild(Path.Combine(directory, "OSRA.Service.exe")));

    private static int ExeFileBuild(string path)
    {
        try
        {
            if (!File.Exists(path)) return 0;
            var text = System.Diagnostics.FileVersionInfo.GetVersionInfo(path).FileVersion;
            return Version.TryParse(text, out var version) ? version.Revision : 0;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException
                                       or System.Security.SecurityException)
        {
            return 0;
        }
    }

    /// <summary>The command the installer also runs to close the tray (#2304): <c>OSRA.Service.exe --close-tray</c>.</summary>
    internal static ProcessStartInfo CloseTrayStartInfo(string serviceExe) =>
        new(serviceExe, "--close-tray") { UseShellExecute = false, CreateNoWindow = true };

    internal static async Task CloseTrayAsync(string serviceExe)
    {
        try
        {
            using var process = Process.Start(CloseTrayStartInfo(serviceExe));
            if (process is null) return;
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(15));
            await process.WaitForExitAsync(cts.Token);
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException or OperationCanceledException)
        {
            // The installer closes the tray itself during the upgrade (#2304); no answer here does not stop the update.
        }
    }

    private static async Task<InstallOutcome> RunMsiAsync(string path)
    {
        try
        {
            var start = new ProcessStartInfo("msiexec.exe", $"/i \"{path}\" /qn /norestart")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
            };
            using var process = Process.Start(start);
            if (process is null) return InstallOutcome.Failed;
            using var cts = new CancellationTokenSource(TimeSpan.FromMinutes(15));
            try
            {
                await process.WaitForExitAsync(cts.Token);
            }
            catch (OperationCanceledException)
            {
                return InstallOutcome.Failed;
            }
            // 0 = installed; 3010 = waiting for the restart (#626, lead 8086921417). Our own service stop during the
            // upgrade can end this process before it returns; the new build then reports `installed` from Started().
            return OutcomeForExitCode(process.ExitCode);
        }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            return InstallOutcome.Failed;
        }
    }

    private static void TryDelete(string path)
    {
        try
        {
            File.Delete(path);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
        }
    }
}

/// <summary>Authenticode: the file's signature must verify, and the signer's certificate is the one we pinned.</summary>
public static class Authenticode
{
    private static readonly Guid GenericVerifyV2 = new("00AAC56B-CD44-11d0-8CC2-00C04FC295EE");

    private const uint WtdUiNone = 2;
    private const uint WtdRevokeNone = 0;
    private const uint WtdChoiceFile = 1;
    private const uint WtdStateActionVerify = 1;
    private const uint WtdStateActionClose = 2;

    /// <summary>SHA-256 thumbprint of the signer certificate, or nil when the signature is missing, broken or untrusted.</summary>
    public static string? SignerThumbprintSha256(string path)
    {
        if (!OperatingSystem.IsWindows()) return null;
        var fileInfo = new WinTrustFileInfo
        {
            cbStruct = (uint)Marshal.SizeOf<WinTrustFileInfo>(),
            pcwszFilePath = path,
        };
        var filePointer = Marshal.AllocHGlobal(Marshal.SizeOf<WinTrustFileInfo>());
        try
        {
            Marshal.StructureToPtr(fileInfo, filePointer, false);
            var data = new WinTrustData
            {
                cbStruct = (uint)Marshal.SizeOf<WinTrustData>(),
                dwUIChoice = WtdUiNone,
                fdwRevocationChecks = WtdRevokeNone,
                dwUnionChoice = WtdChoiceFile,
                pFile = filePointer,
                dwStateAction = WtdStateActionVerify,
            };
            var result = WinVerifyTrust(IntPtr.Zero, GenericVerifyV2, ref data);
            data.dwStateAction = WtdStateActionClose;
            if (data.hWVTStateData != IntPtr.Zero) WinVerifyTrust(IntPtr.Zero, GenericVerifyV2, ref data);
            if (result != 0) return null;
            using var certificate = System.Security.Cryptography.X509Certificates.X509Certificate2.CreateFromSignedFile(path);
            return certificate.GetCertHashString(HashAlgorithmName.SHA256).ToLowerInvariant();
        }
        catch (Exception ex) when (ex is CryptographicException or System.ComponentModel.Win32Exception or FormatException)
        {
            return null;
        }
        finally
        {
            Marshal.FreeHGlobal(filePointer);
        }
    }

    [DllImport("wintrust.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern uint WinVerifyTrust(IntPtr hwnd, [MarshalAs(UnmanagedType.LPStruct)] Guid action, ref WinTrustData data);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WinTrustFileInfo
    {
        public uint cbStruct;
        [MarshalAs(UnmanagedType.LPWStr)] public string pcwszFilePath;
        public IntPtr hFile;
        public IntPtr pgKnownSubject;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WinTrustData
    {
        public uint cbStruct;
        public IntPtr pPolicyCallbackData;
        public IntPtr pSIPClientData;
        public uint dwUIChoice;
        public uint fdwRevocationChecks;
        public uint dwUnionChoice;
        public IntPtr pFile;
        public uint dwStateAction;
        public IntPtr hWVTStateData;
        public IntPtr pwszURLReference;
        public uint dwProvFlags;
        public uint dwUIContext;
        public IntPtr pSignatureSettings;
    }
}

/// <summary>Reads ProductName and ProductVersion from an MSI's own Property table through msi.dll.</summary>
public static class MsiPackage
{
    public static (string? Name, string? Version) ReadProduct(string path)
    {
        if (!OperatingSystem.IsWindows()) return (null, null);
        IntPtr database = IntPtr.Zero;
        try
        {
            if (MsiOpenDatabase(path, IntPtr.Zero, out database) != 0) return (null, null);
            return (ReadProperty(database, "ProductName"), ReadProperty(database, "ProductVersion"));
        }
        finally
        {
            if (database != IntPtr.Zero) MsiCloseHandle(database);
        }
    }

    private static string? ReadProperty(IntPtr database, string property)
    {
        IntPtr view = IntPtr.Zero;
        try
        {
            var query = $"SELECT `Value` FROM `Property` WHERE `Property` = '{property}'";
            if (MsiDatabaseOpenView(database, query, out view) != 0) return null;
            if (MsiViewExecute(view, IntPtr.Zero) != 0) return null;
            if (MsiViewFetch(view, out var record) != 0) return null;
            try
            {
                var length = 256u;
                var buffer = new StringBuilder((int)length);
                if (MsiRecordGetString(record, 1, buffer, ref length) != 0) return null;
                return buffer.ToString();
            }
            finally
            {
                MsiCloseHandle(record);
            }
        }
        finally
        {
            if (view != IntPtr.Zero) MsiCloseHandle(view);
        }
    }

    [DllImport("msi.dll", CharSet = CharSet.Unicode)]
    private static extern uint MsiOpenDatabase(string databasePath, IntPtr persist, out IntPtr database);

    [DllImport("msi.dll", CharSet = CharSet.Unicode)]
    private static extern uint MsiDatabaseOpenView(IntPtr database, string query, out IntPtr view);

    [DllImport("msi.dll")]
    private static extern uint MsiViewExecute(IntPtr view, IntPtr record);

    [DllImport("msi.dll")]
    private static extern uint MsiViewFetch(IntPtr view, out IntPtr record);

    [DllImport("msi.dll", CharSet = CharSet.Unicode)]
    private static extern uint MsiRecordGetString(IntPtr record, uint field, StringBuilder buffer, ref uint length);

    [DllImport("msi.dll")]
    private static extern uint MsiCloseHandle(IntPtr handle);
}

/// <summary>For the normal report: the last update check. Nil while the updater is off or has not checked yet.</summary>
public interface IUpdateReporter
{
    UpdateReport? Report();
    string ChannelName { get; }
}

/// <summary>The service's update worker: one check at start and then every minute (the updater decides when a manifest is due).</summary>
public sealed class WindowsUpdateRunner : BackgroundService, IUpdateReporter
{
    private static readonly TimeSpan Tick = TimeSpan.FromMinutes(1);
    private readonly WindowsUpdater _updater;
    private readonly UpdateChannel _channel;
    private readonly ILogger<WindowsUpdateRunner> _log;

    public WindowsUpdateRunner(ILogger<WindowsUpdateRunner> log, ClosedComputer? closed = null)
        : this(new UpdateEnvironment(UpdateChannel.BuiltIn, DesktopClientIdentity.Build, new FileUpdateStore(),
            () => DateTimeOffset.UtcNow,
            ct => UpdateInstaller.FetchAsync(SharedHttp.Value, UpdateChannel.BuiltIn, ct),
            (manifest, path, ct) => UpdateInstaller.DownloadAsync(SharedHttp.Value, manifest, path, ct),
            (manifest, path, _) => Task.FromResult(UpdateInstaller.Inspect(UpdateChannel.BuiltIn, manifest, path)),
            (_, path, closedNow, _) => UpdateInstaller.InstallAsync(path, closedNow),
            message => log.LogInformation("Update: {Message}", message))
        {
            WindowsTooOld = WindowsSupport.ThisComputerIsTooOld,
            InstalledProgramBuilds = () => UpdateInstaller.InstalledProgramBuildsIn(AppContext.BaseDirectory),
            // #241: the service's own answer, shared with the service host. Without it (never in the service host) the
            // update does not install: an answer that cannot be read counts as closed.
            IsComputerClosed = closed is null ? static () => true : closed.IsClosedNow,
        }, log)
    {
    }

    internal WindowsUpdateRunner(UpdateEnvironment environment, ILogger<WindowsUpdateRunner> log)
    {
        _channel = environment.Channel;
        _updater = new WindowsUpdater(environment);
        _log = log;
    }

    public string ChannelName => _channel.Name;

    public UpdateReport? Report() => _updater.Report();

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        try
        {
            _updater.Started();
            using var timer = new PeriodicTimer(Tick);
            while (true)
            {
                try
                {
                    await _updater.LookAsync(stoppingToken);
                }
                catch (OperationCanceledException)
                {
                    throw;
                }
                catch (Exception ex)
                {
                    _log.LogError(ex, "Update check failed");
                }
                if (!await timer.WaitForNextTickAsync(stoppingToken)) break;
            }
        }
        catch (OperationCanceledException)
        {
        }
    }

    private static readonly Lazy<HttpClient> SharedHttp = new(UpdateInstaller.CreateHttpClient);
}
