using System.Security.AccessControl;
using Microsoft.Win32;
using System.Security.Principal;
using System.Text.Json;

namespace FamilyShield.Agent.Services.Update;

/// <summary>What the updater keeps on disk: its memory and the one downloaded package. Root's folder on Windows.</summary>
public interface IUpdateStore
{
    UpdateMemory Load();
    bool Save(UpdateMemory memory);
    string PackagePath(string sha256);
    bool PackageExists(string sha256, long size);
    void DeletePackage(string sha256);

    /// <summary>
    /// #626 follow-up 4 (Ahmed 8089783458): true when the store cannot be used right now — its folder is untrusted,
    /// unreadable or unwritable, so the last Load or Save failed. The updater then reports a failed check with reason
    /// `storage`, uses no try, and tries to use the store again at the next look.
    /// </summary>
    bool Unusable { get; }

    /// <summary>
    /// #626 follow-up 4 (lead 8092406238): true when the last Load could not read the memory (the folder could not be
    /// used or the file could not be read, for example because another program held it). The memory in use may then be
    /// empty while the good file is still there, so the updater reads again before it saves anything. A Load that worked
    /// — the file read, or gone, or damaged and replaced by a fresh memory — clears it.
    /// </summary>
    bool LoadFailed { get; }
}

/// <summary>Everything outside the updater's own decisions, so tests run it with their own clock, server and disk.</summary>
public sealed record UpdateEnvironment(
    UpdateChannel Channel,
    int RunningBuild,
    IUpdateStore Store,
    Func<DateTimeOffset> Now,
    Func<CancellationToken, Task<(byte[] Json, byte[] Signature)?>> Fetch,
    Func<UpdateManifest, string, CancellationToken, Task<UpdateProblem?>> Download,
    Func<UpdateManifest, string, CancellationToken, Task<UpdateProblem?>> Inspect,
    Func<UpdateManifest, string, CancellationToken, Task<InstallOutcome>> Install,
    Action<string> Log)
{
    /// <summary>
    /// True when this Windows is below the installer's limit (#2287): the update is held with its own reason, uses no
    /// try, and is asked again at every check so it goes on by itself once Windows is updated.
    /// </summary>
    public Func<bool> WindowsTooOld { get; init; } = static () => false;

    /// <summary>
    /// The builds (fourth version number) of the installed files OSRA.exe and OSRA.Service.exe beside the service
    /// (their FileVersion), or 0 for one that cannot be read. The running service's own build is <c>RunningBuild</c>.
    /// </summary>
    public Func<(int TrayExe, int ServiceExe)> InstalledProgramBuilds { get; init; } = static () => (0, 0);

    /// <summary>
    /// #626 follow-up 3 (lead 8096863856 point 3): the id of this start of Windows (WindowsStart.Id(): a volatile
    /// registry value only SYSTEM and administrators write, a new one after each restart of Windows), or null when it
    /// cannot be read. Kept beside RebootPending so a service start without a Windows restart decides nothing.
    /// </summary>
    public Func<string?> WindowsStarted { get; init; } = static () =>
    {
            try { return UpdaterWindowsStart.Id(); }
        catch (Exception) { return null; }
    };
}

/// <summary>
/// The Windows app updates itself (ADR-0041 D4, #626). Only a signed manifest starts an update: no command from the
/// server, no user action and no file on the computer does. Off while the build knows no manifest key or signer
/// (<see cref="UpdateChannel.IsOn"/>): then it asks nobody and writes nothing. Mirrors the Mac's Updater.
/// </summary>
public sealed class WindowsUpdater
{
    private static readonly TimeSpan DownloadAgainAfter = TimeSpan.FromHours(1);

    private readonly UpdateEnvironment _env;
    private readonly UpdateMemory _memory;
    private UpdateManifest? _wanted;
    private DateTimeOffset _nextQuestion;
    private DateTimeOffset _nextDownload = DateTimeOffset.MinValue;
    private string? _heldSha;
    private bool _announcedOff;
    private bool _storageLogged;
    private bool _startCheckPending;

    public WindowsUpdater(UpdateEnvironment environment)
    {
        _env = environment;
        _memory = environment.Store.Load();
        _nextQuestion = environment.Now() + UpdatePolicy.RestAfterStart;
    }

    /// <summary>For the normal report; nil while updates are off.</summary>
    public UpdateReport? Report() => _env.Channel.IsOn ? _memory.Last : null;

    /// <summary>First, so the service that this update restarted learns that it runs.</summary>
    public void Started()
    {
        // #626 follow-up 4 (lead 8093386148; Codex 8093348791): Started() runs once, right after the constructor. If the
        // state file could not be read then, the memory is empty and the decision cannot be made: remember it, and make
        // it exactly once after the first good read (in LookAsync, before the waiting-for-a-restart return). Nothing can
        // have been installed in between, because nothing starts while the store is unusable.
        if (_env.Store.LoadFailed)
        {
            _startCheckPending = true;
            return;
        }
        var now = _env.Now();
        // #626 (leads 8086921417 and 8087955081): msiexec answered 3010, so the update waited for the restart. Now all
        // three must be the new build: the running service's own build, and on disk OSRA.exe and OSRA.Service.exe
        // (their FileVersion). Anything else, or a version that cannot be read (0), is a failed try.
        if (_memory.RebootPending is { } waiting)
        {
            // #626 follow-up 3 (lead 8096863856 point 3): Started() also runs when only our service starts again, with
            // no restart of Windows. The Windows start keeps its id (WindowsStart.Id(), the same volatile id the PIN
            // count uses); the same id as when 3010 was recorded means Windows has not restarted: the update keeps
            // waiting and nothing is decided. An id that cannot be read falls back to the build comparison below.
            if (waiting.WindowsStart is { } recordedStart && WindowsStartId() is { } currentStart &&
                string.Equals(recordedStart, currentStart, StringComparison.Ordinal))
                return;
            _memory.RebootPending = null;
            _memory.InstallingNow = null;
            var (trayExe, serviceExe) = _env.InstalledProgramBuilds();
            if (_env.RunningBuild >= waiting.Build && trayExe >= waiting.Build && serviceExe >= waiting.Build)
            {
                _memory.Last = UpdateReport.Installed(now, _env.RunningBuild);
                if (Save()) _env.Log($"event=updated build={_env.RunningBuild}");
                else _env.Log("event=update_save_failed");
            }
            else
            {
                if (_memory.NewestBuild > waiting.Build)
                {
                    // #626 follow-up 3 (lead 8096863856 point 1): a newer build is already remembered and was never
                    // tried. The failure is for the build that waited, and it uses neither a try nor the day of the
                    // newer one (Tries and LastTry stay as they are).
                    _memory.Last = UpdateReport.Failed(now, UpdateProblem.InstallerFailed, waiting.Build);
                    Save();
                }
                else
                {
                    _memory.Failed(UpdateProblem.InstallerFailed, now);
                    Save();
                }
                _env.Log($"event=update_failed reason={UpdateProblem.InstallerFailed.Code()}");
            }
            return;
        }
        if (_memory.InstallingNow is not { } installing || installing.Build > _env.RunningBuild) return;
        _memory.InstallingNow = null;
        _memory.Last = UpdateReport.Installed(now, _env.RunningBuild);
        if (Save()) _env.Log($"event=updated build={_env.RunningBuild}");
        else _env.Log("event=update_save_failed");
    }

    /// <summary>One turn of the loop: read the manifest when due, then download, check and install a newer one.</summary>
    public async Task LookAsync(CancellationToken cancellationToken = default)
    {
        if (!_env.Channel.IsOn)
        {
            if (!_announcedOff)
            {
                _announcedOff = true;
                _env.Log("event=updates_off");
            }
            return;
        }

        var now = _env.Now();
        // #626 follow-up 4 (Ahmed 8089783458 point 4; lead 8092406238): a store that cannot be used (untrusted or
        // unwritable folder, or a state file that cannot be read) is reported as a failed check with reason `storage`;
        // no try is used, nothing is fetched, downloaded or installed, and the next look asks again.
        if (_env.Store.Unusable)
        {
            if (_env.Store.LoadFailed)
            {
                // The read in the constructor failed, so the memory in use may be empty while the good file is still
                // there (another program held it for a moment). Read again first: only a read that works — the file
                // read, gone, or damaged and replaced by a fresh memory — may be followed by a save. The empty memory
                // never overwrites the good one (tries, the newest build, a waiting restart).
                var loaded = _env.Store.Load();
                if (_env.Store.Unusable)
                {
                    ReportStorage(now);
                    return;
                }
                Restore(loaded);
                _storageLogged = false;
                // #626 follow-up 4 (lead 8093386148; Codex 8093348791): Started() met a failed read at the start, so its
                // decision was remembered: make it now, exactly once, on the memory that is finally read.
                if (_startCheckPending)
                {
                    _startCheckPending = false;
                    Started();
                }
                // The restored memory may be waiting for a restart: the rule above applies to it as if it had been
                // read at the start, so nothing is started on top of a half-finished update.
                if (_memory.RebootPending is not null) return;
            }
            else if (!Save())
            {
                // A save that failed before: try it again; a save that works clears the error and the look goes on.
                ReportStorage(now);
                return;
            }
        }
        _storageLogged = false;

        var before = _memory.Clone();
        _memory.Correct(now);
        if (!Same(before, _memory)) Save();
        _nextQuestion = Min(_nextQuestion, now + UpdatePolicy.AskEvery);
        _nextDownload = Min(_nextDownload, now + DownloadAgainAfter);

        // #626 follow-up 3 (Ahmed 8089783458 point 3; lead 8086921417): msiexec answered 3010, so the update waits for a
        // restart of Windows. The report says so — `waiting_for_restart`, with the build it waits on — not `downloaded`
        // and not `installed`. The server is still asked on the normal cadence, so a newer manifest (urgent or not) is
        // seen and remembered in the freeze memory; nothing is downloaded or installed before the restart (the pending
        // update's files are in use and the restart is the next step). After the restart Started() compares the three
        // programs and decides installed or a failed try; the normal look then installs a newer manifest.
        // The branch stands after Correct() and `_nextQuestion = Min(...)` (lead 8096863856 point 2): with the date set
        // back while it waits, the six-hour question still comes within six hours of the new date.
        if (_memory.RebootPending is { } rebootWaiting)
        {
            if (_memory.Last is not { Result: "waiting_for_restart" } waitingReport || waitingReport.Build != rebootWaiting.Build)
            {
                _memory.Last = UpdateReport.WaitingForRestart(now, rebootWaiting.Build);
                Save();
            }
            if (now >= _nextQuestion)
            {
                _nextQuestion = now + UpdatePolicy.AskEvery;
                await AskAsync(cancellationToken, keepReport: true);
            }
            return;
        }

        if (_memory.InstallingNow is { } installing)
        {
            if (UpdatePolicy.Ended(installing, now) is null) return;
            _memory.InstallingNow = null;
            _env.Store.DeletePackage(installing.Sha256);
            Fail(UpdateProblem.Interrupted, now);
            return;
        }

        if (now >= _nextQuestion)
        {
            _nextQuestion = now + UpdatePolicy.AskEvery;
            await AskAsync(cancellationToken);
        }
        if (_wanted is not { } wanted || wanted.Build <= _env.RunningBuild || now >= wanted.ExpiresAt ||
            !UpdatePolicy.MayTry(_memory, now)) return;

        // #2287: the same limit the installer asks. Below it nothing is downloaded; the reason is its own
        // ("windows_too_old"), no try is used (Tries and LastTry stay), and the next check asks again.
        if (_env.WindowsTooOld())
        {
            var already = _memory.Last is { Result: "failed", Problem: UpdateProblem.WindowsTooOld } last &&
                          last.Build == wanted.Build;
            _memory.Last = UpdateReport.Failed(now, UpdateProblem.WindowsTooOld, wanted.Build);
            Save();
            if (!already) _env.Log($"event=update_failed reason={UpdateProblem.WindowsTooOld.Code()}");
            return;
        }

        var path = _env.Store.PackagePath(wanted.Sha256);
        if (_heldSha != wanted.Sha256)
        {
            if (!_env.Store.PackageExists(wanted.Sha256, wanted.Size))
            {
                if (now < _nextDownload) return;
                if (await _env.Download(wanted, path, cancellationToken) is { } downloadProblem)
                {
                    DownloadFailed(downloadProblem, now);
                    return;
                }
            }
            if (await _env.Inspect(wanted, path, cancellationToken) is { } problem)
            {
                _env.Store.DeletePackage(wanted.Sha256);
                _heldSha = null;
                Fail(problem, now);
                return;
            }
            _heldSha = wanted.Sha256;
            _memory.Last = UpdateReport.Downloaded(now, wanted.Build);
            Save();
            _env.Log($"event=update_downloaded build={wanted.Build}");
        }

        // The checks take a while; the file is read again right before msiexec runs.
        if (await _env.Inspect(wanted, path, cancellationToken) is { } checkProblem)
        {
            _env.Store.DeletePackage(wanted.Sha256);
            _heldSha = null;
            Fail(checkProblem, now);
            return;
        }
        await InstallAsync(wanted, path, cancellationToken);
    }

    /// <summary>#626 follow-up 3 (lead 8096863856 point 3): the id of this start of Windows, or null when it cannot be read.</summary>
    private string? WindowsStartId()
    {
        try
        {
            return _env.WindowsStarted();
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// <summary>Asks the server for the manifest and records what it says.</summary>
    /// <param name="keepReport">#626 follow-up 3: an ask while the update waits for a restart leaves the report as `waiting_for_restart`; it still records what the server says (the freeze memory, the log).</param>
    private async Task AskAsync(CancellationToken cancellationToken, bool keepReport = false)
    {
        var answer = await _env.Fetch(cancellationToken);
        if (answer is null) return;
        var now = _env.Now();
        var before = _memory.Clone();
        try
        {
            var manifest = UpdateManifest.Read(answer.Value.Json, answer.Value.Signature, _env.Channel, now);
            _memory.Take(manifest, now);
            if (!keepReport && manifest.Build <= _env.RunningBuild) _memory.Last = UpdateReport.UpToDate(now);
            // What cannot be remembered is not used: an older manifest could follow it.
            if (!Save())
            {
                Restore(before);
                return;
            }
            if (_wanted != manifest) _nextDownload = DateTimeOffset.MinValue;
            _wanted = manifest;
        }
        catch (UpdateProblemException ex)
        {
            if (!keepReport) _memory.Last = UpdateReport.Failed(now, ex.Problem, _memory.NewestBuild > 0 ? _memory.NewestBuild : null);
            Save();
            _env.Log($"event=update_refused reason={ex.Problem.Code()}");
        }
    }

    private async Task InstallAsync(UpdateManifest manifest, string path, CancellationToken cancellationToken)
    {
        _memory.InstallingNow = new UpdateMemory.Installing
        {
            Build = manifest.Build,
            Sha256 = manifest.Sha256,
            StartedAt = _env.Now(),
        };
        // Without this entry a version that never starts would be installed again and again.
        if (!Save())
        {
            _memory.InstallingNow = null;
            return;
        }
        _env.Log($"event=update_installing build={manifest.Build}");
        var outcome = await _env.Install(manifest, path, cancellationToken);
        if (outcome == InstallOutcome.Installed) return;
        if (outcome == InstallOutcome.RebootRequired)
        {
            // 3010: the update waits for the restart. Its own report state, no "installed" to the parent, no try used,
            // one log line.
            _memory.InstallingNow = null;
            _memory.RebootPending = new UpdateMemory.RebootWaiting
            {
                Build = manifest.Build,
                Sha256 = manifest.Sha256,
                WindowsStart = WindowsStartId(),
            };
            _memory.Last = UpdateReport.WaitingForRestart(_env.Now(), manifest.Build);
            _env.Store.DeletePackage(manifest.Sha256);
            _heldSha = null;
            Save();
            _env.Log($"event=update_reboot_required build={manifest.Build}");
            return;
        }
        _memory.InstallingNow = null;
        _env.Store.DeletePackage(manifest.Sha256);
        _heldSha = null;
        Fail(UpdateProblem.InstallerFailed, _env.Now());
    }

    /// <summary>#626 follow-up 4: the store cannot be used — a failed check with reason `storage`, no try, one log line.</summary>
    private void ReportStorage(DateTimeOffset now)
    {
        var failedBuild = _memory.NewestBuild > 0 ? _memory.NewestBuild : (int?)null;
        _memory.Last = UpdateReport.Failed(now, UpdateProblem.Storage, failedBuild);
        if (!_storageLogged)
        {
            _storageLogged = true;
            _env.Log($"event=update_failed reason={UpdateProblem.Storage.Code()}");
        }
    }

    private void DownloadFailed(UpdateProblem problem, DateTimeOffset now)
    {
        _env.Store.DeletePackage(_wanted?.Sha256 ?? "");
        _heldSha = null;
        // A bad connection says nothing about the package, so it uses up no try.
        if (problem == UpdateProblem.Download)
        {
            _nextDownload = now + DownloadAgainAfter;
            _memory.Last = UpdateReport.Failed(now, problem, _memory.NewestBuild > 0 ? _memory.NewestBuild : null);
            Save();
            _env.Log($"event=update_failed reason={problem.Code()}");
            return;
        }
        Fail(problem, now);
    }

    private void Fail(UpdateProblem problem, DateTimeOffset now)
    {
        _memory.Failed(problem, now);
        Save();
        _env.Log($"event=update_failed reason={problem.Code()}");
    }

    private bool Save() => _env.Store.Save(_memory);

    private void Restore(UpdateMemory copy)
    {
        _memory.NewestBuild = copy.NewestBuild;
        _memory.NewestRelease = copy.NewestRelease;
        _memory.FirstSeen = copy.FirstSeen;
        _memory.Tries = copy.Tries;
        _memory.LastTry = copy.LastTry;
        _memory.Last = copy.Last;
        _memory.InstallingNow = copy.InstallingNow;
        _memory.RebootPending = copy.RebootPending;
    }

    private static bool Same(UpdateMemory a, UpdateMemory b) =>
        a.FirstSeen == b.FirstSeen && a.LastTry == b.LastTry;

    private static DateTimeOffset Min(DateTimeOffset a, DateTimeOffset b) => a < b ? a : b;
}

/// <summary>
/// Root's file under %ProgramData%\OSRA\updates: the memory and the downloaded package, ACLs SYSTEM and Administrators
/// only, written beside the real file and renamed (same pattern as FileDesktopRestrictionStore).
/// </summary>
public sealed class FileUpdateStore : IUpdateStore
{
    private const string SystemSid = "S-1-5-18";
    private const string AdministratorsSid = "S-1-5-32-544";
    private static readonly JsonSerializerOptions JsonOptions = new(JsonSerializerDefaults.Web) { WriteIndented = false };

    private readonly string _directory;
    private readonly Action<string, string>? _replace;
    private readonly Func<DirectoryInfo, bool>? _directoryIsTrusted;
    private readonly Action<DirectoryInfo> _protect;
    private readonly Func<FileSecurity?> _fileSecurity;

    public FileUpdateStore(string? directory = null, Action<string, string>? replace = null,
        Func<DirectoryInfo, bool>? directoryIsTrusted = null, Action<DirectoryInfo>? protect = null,
        Func<FileSecurity?>? fileSecurity = null)
    {
        _directory = directory ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "OSRA", "updates");
        _replace = replace;
        _directoryIsTrusted = directoryIsTrusted;
        _protect = protect ?? (d => d.SetAccessControl(ProtectedDirectory()));
        _fileSecurity = fileSecurity ?? FileDesktopRestrictionStore.ProtectedFile;
    }

    public string Directory => _directory;

    /// <summary>The last exception Save or Load met, for tests and logs (never a secret). Cleared by a Load or Save that works.</summary>
    public Exception? LastError { get; private set; }

    /// <summary>#626 follow-up 4: true while the last Load or Save could not use the store (folder untrusted, unreadable or unwritable).</summary>
    public bool Unusable => LastError is not null;

    /// <summary>
    /// #626 follow-up 4 (lead 8092406238): true when the last Load could not read the memory. A Load that worked — the
    /// file read, gone, or damaged (a fresh memory) — or a Save that worked clears it.
    /// </summary>
    public bool LoadFailed { get; private set; }

    public UpdateMemory Load()
    {
        string text;
        try
        {
            SecureDirectory();
            var path = StatePath;
            if (!File.Exists(path))
            {
                LoadFailed = false;
                LastError = null;
                return new UpdateMemory();
            }
            text = File.ReadAllText(path);
            LoadFailed = false;
            LastError = null;
        }
        catch (Exception ex) when (ex is IOException or SystemException or UnauthorizedAccessException)
        {
            LastError = ex;
            LoadFailed = true;
            return new UpdateMemory();
        }
        try
        {
            return JsonSerializer.Deserialize<UpdateMemory>(text, JsonOptions) ?? new UpdateMemory();
        }
        catch (JsonException)
        {
            // A damaged state file is not the folder's fault: a fresh memory, as before, and the next Save replaces it.
            return new UpdateMemory();
        }
    }

    public bool Save(UpdateMemory memory)
    {
        try
        {
            SecureDirectory();
            var temporary = StatePath + ".tmp";
            File.Delete(temporary);
            var security = _fileSecurity();
            using (var stream = security is null
                       ? new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.Read, 4096, FileOptions.SequentialScan)
                       : new FileInfo(temporary).Create(FileMode.CreateNew, FileSystemRights.FullControl, FileShare.Read, 4096,
                           FileOptions.SequentialScan, security))
            using (var writer = new StreamWriter(stream))
            {
                writer.Write(JsonSerializer.Serialize(memory, JsonOptions));
                writer.Flush();
                stream.Flush(flushToDisk: true);
            }
            if (File.Exists(StatePath))
            {
                if (_replace is not null) _replace(temporary, StatePath);
                else File.Replace(temporary, StatePath, destinationBackupFileName: null);
            }
            else File.Move(temporary, StatePath);
            LastError = null;
            LoadFailed = false;
            return true;
        }
        catch (Exception ex) when (ex is IOException or SystemException or UnauthorizedAccessException)
        {
            LastError = ex;
            return false;
        }
    }

    public string PackagePath(string sha256)
    {
        if (sha256.Length != 64 || !sha256.All(c => char.IsAsciiHexDigitLower(c) || char.IsAsciiDigit(c)))
            throw new ArgumentException("Not a SHA-256.", nameof(sha256));
        return Path.Combine(_directory, $"OSRA-Kids-{sha256}.msi");
    }

    public bool PackageExists(string sha256, long size)
    {
        try
        {
            var file = new FileInfo(PackagePath(sha256));
            return file.Exists && file.Length == size;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException)
        {
            return false;
        }
    }

    public void DeletePackage(string sha256)
    {
        try
        {
            if (sha256.Length == 64) File.Delete(PackagePath(sha256));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
        }
    }

    private string StatePath => Path.Combine(_directory, "state.json");

    private DirectoryInfo SecureDirectory()
    {
        var directory = new DirectoryInfo(_directory);
        if (!directory.Exists) System.IO.Directory.CreateDirectory(_directory);
        directory.Refresh();
        if (directory.Attributes.HasFlag(FileAttributes.ReparsePoint))
            throw new UnauthorizedAccessException("The update directory must not be a reparse point.");
        if (_directoryIsTrusted is not null)
        {
            if (!_directoryIsTrusted(directory)) throw new UnauthorizedAccessException("The update directory is not trusted.");
        }
        else
        {
            var security = directory.GetAccessControl();
            var owner = security.GetOwner(typeof(SecurityIdentifier))?.Value;
            if (owner != SystemSid && owner != AdministratorsSid)
                throw new UnauthorizedAccessException("The update directory owner is not trusted.");
            foreach (var rule in security.GetAccessRules(true, false, typeof(SecurityIdentifier))
                         .Cast<FileSystemAccessRule>())
            {
                if (rule.AccessControlType == AccessControlType.Allow &&
                    rule.IdentityReference.Value != SystemSid && rule.IdentityReference.Value != AdministratorsSid &&
                    (rule.FileSystemRights & (FileSystemRights.Write | FileSystemRights.Modify | FileSystemRights.FullControl |
                        FileSystemRights.Delete | FileSystemRights.CreateFiles | FileSystemRights.CreateDirectories)) != 0)
                    throw new UnauthorizedAccessException("Another principal can write the update directory.");
            }
        }
        _protect(directory);
        return directory;
    }

    private static DirectorySecurity ProtectedDirectory()
    {
        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        security.AddAccessRule(new FileSystemAccessRule(
            new SecurityIdentifier(SystemSid), FileSystemRights.FullControl, AccessControlType.Allow));
        security.AddAccessRule(new FileSystemAccessRule(
            new SecurityIdentifier(AdministratorsSid), FileSystemRights.FullControl, AccessControlType.Allow));
        return security;
    }
}

/// <summary>
/// #626 follow-up 3 (lead 8096863856 point 3): the id of this start of Windows, kept in a volatile registry value that
/// Windows drops when it shuts down and that only SYSTEM and administrators may write. The same id on the next start
/// of the service means Windows has not restarted (a fast-startup "Shut down" is not a real restart either), so an
/// update waiting for the restart decides nothing yet.
/// </summary>
internal static class UpdaterWindowsStart
{
    private const string KeyPath = @"SOFTWARE\OSRA\UpdaterStart";

    public static string? Id()
    {
        try
        {
            using var key = Registry.LocalMachine.CreateSubKey(KeyPath, writable: true, RegistryOptions.Volatile);
            if (key.GetValue("Id") is string { Length: > 0 } id) return id;
            id = Guid.NewGuid().ToString("N");
            key.SetValue("Id", id);
            return id;
        }
        catch (Exception ex) when (ex is UnauthorizedAccessException or System.Security.SecurityException or IOException)
        {
            return null;
        }
    }
}
