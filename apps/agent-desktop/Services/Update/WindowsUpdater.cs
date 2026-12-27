using System.Security.AccessControl;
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
    Func<UpdateManifest, string, Func<bool>, CancellationToken, Task<InstallOutcome>> Install,
    Action<string> Log)
{
    /// <summary>
    /// True when this Windows is below the installer's limit (#2287): the update is held with its own reason, uses no
    /// try, and is asked again at every check so it goes on by itself once Windows is updated.
    /// </summary>
    public Func<bool> WindowsTooOld { get; init; } = static () => false;

    /// <summary>
    /// #241 (lead 8089801590, 8090257598; Ahmed 8089783684): one question to the service — is the computer closed right
    /// now? Asked before anything is started (and before the held file is read again), and handed on to
    /// <see cref="Install"/> so the installer asks once more right before msiexec starts. A throw counts as closed.
    /// </summary>
    public Func<bool> IsComputerClosed { get; init; } = static () => false;

    /// <summary>
    /// #626 / osra#241 (lead 8092905813, 8093386387 point 1; Ahmed 8093641876): is somebody signed in at the computer
    /// right now? No update runs while anybody is signed in (a locked session, one in the background and one switched
    /// away from count). Asked twice like the closed question: before the installation is started, and handed on to
    /// <see cref="Install"/> so the installer asks once more right before msiexec. A throw counts as signed in.
    /// </summary>
    public Func<bool> IsSomebodySignedIn { get; init; } = static () => false;

    /// <summary>
    /// The builds (fourth version number) of the installed files OSRA.exe and OSRA.Service.exe beside the service
    /// (their FileVersion), or 0 for one that cannot be read. The running service's own build is <c>RunningBuild</c>.
    /// </summary>
    public Func<(int TrayExe, int ServiceExe)> InstalledProgramBuilds { get; init; } = static () => (0, 0);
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
    private string? _waitingReason;
    private string? _blockedBy;
    private bool _savePending;
    private bool _saveProblemLogged;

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
        var now = _env.Now();
        // #626 (leads 8086921417 and 8087955081): msiexec answered 3010, so the update waited for the restart. Now all
        // three must be the new build: the running service's own build, and on disk OSRA.exe and OSRA.Service.exe
        // (their FileVersion). Anything else, or a version that cannot be read (0), is a failed try.
        if (_memory.RebootPending is { } waiting)
        {
            _memory.RebootPending = null;
            _memory.InstallingNow = null;
            var (trayExe, serviceExe) = _env.InstalledProgramBuilds();
            if (_env.RunningBuild >= waiting.Build && trayExe >= waiting.Build && serviceExe >= waiting.Build)
            {
                _memory.Last = UpdateReport.Installed(now, _env.RunningBuild);
                ClearSignInHold();
                if (Save()) _env.Log($"event=updated build={_env.RunningBuild}");
                else _env.Log("event=update_save_failed");
            }
            else
            {
                _memory.Failed(UpdateProblem.InstallerFailed, now);
                Save();
                _env.Log($"event=update_failed reason={UpdateProblem.InstallerFailed.Code()}");
            }
            return;
        }
        if (_memory.InstallingNow is not { } installing || installing.Build > _env.RunningBuild) return;
        _memory.InstallingNow = null;
        // #626 (Codex 8094906836; lead 8094927024): "installed" is reported only when the service that runs, the
        // tray's file and the service's file all have the new build, whichever mark is on the disk (an InstallingNow
        // marker left on the disk by a failed write looks the same as a real one); an unreadable version counts as
        // old. Running service new with a file old or unreadable: a failed try, never installed. Running service
        // still old (the line above): the interrupted attempt stays, as today.
        var (trayFile, serviceFile) = _env.InstalledProgramBuilds();
        if (_env.RunningBuild >= installing.Build && trayFile >= installing.Build && serviceFile >= installing.Build)
        {
            _memory.Last = UpdateReport.Installed(now, _env.RunningBuild);
            ClearSignInHold();
            if (Save()) _env.Log($"event=updated build={_env.RunningBuild}");
            else _env.Log("event=update_save_failed");
        }
        else
        {
            _memory.Failed(UpdateProblem.InstallerFailed, now);
            Save();
            _env.Log($"event=update_failed reason={UpdateProblem.InstallerFailed.Code()}");
        }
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

        // #626/#241 (Codex 8094849353, 8094906836; lead 8094892012 point 1, 8094927024): a marker write that failed —
        // the clearance of InstallingNow after a late refusal, or the RebootPending mark after 3010 — is tried again
        // at every look, before anything else is asked or downloaded and before the early return while a restart
        // waits. While it still cannot be written: the storage problem is reported, and nothing else happens.
        var now = _env.Now();
        if (_savePending && !RetryPendingSave())
        {
            ReportSaveProblem(now);
            return;
        }

        // #626 (lead 8086921417): waiting for a restart after 3010 — not downloaded or started again while it waits; the
        // restart's Started() compares the two programs and decides installed or a failed try.
        if (_memory.RebootPending is not null) return;

        var before = _memory.Clone();
        _memory.Correct(now);
        if (!Same(before, _memory)) Save();
        _nextQuestion = Min(_nextQuestion, now + UpdatePolicy.AskEvery);
        _nextDownload = Min(_nextDownload, now + DownloadAgainAfter);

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

        // #241 and #626: nothing starts while the computer is closed, and no update runs while anybody is signed in.
        // Asked here, before anything is started (and before the file is read again, so a computer kept closed overnight
        // does not hash the package every minute); the installer asks once more right before msiexec runs. Waiting uses
        // no try; the report stays `downloaded`.
        if (NotAllowedNow())
        {
            var reason = _blockedBy ?? "computer_closed";
            if (reason == "somebody_signed_in") HoldForSignIn(now, wanted.Build);
            WaitWhileNotAllowed(reason);
            return;
        }
        _waitingReason = null;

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

    private async Task AskAsync(CancellationToken cancellationToken)
    {
        var answer = await _env.Fetch(cancellationToken);
        if (answer is null) return;
        var now = _env.Now();
        var before = _memory.Clone();
        try
        {
            var manifest = UpdateManifest.Read(answer.Value.Json, answer.Value.Signature, _env.Channel, now);
            _memory.Take(manifest, now);
            if (manifest.Build <= _env.RunningBuild) _memory.Last = UpdateReport.UpToDate(now);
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
            _memory.Last = UpdateReport.Failed(now, ex.Problem, _memory.NewestBuild > 0 ? _memory.NewestBuild : null);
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
        var outcome = await _env.Install(manifest, path, NotAllowedNow, cancellationToken);
        if (outcome == InstallOutcome.Installed) return;
        if (outcome == InstallOutcome.Closed)
        {
            // #241 and #626: between the two questions the computer can be closed (a Lock can arrive) or somebody can
            // sign in: nothing was started, no try used, the report stays as it was, and it is asked again at the next look.
            var now = _env.Now();
            var blockedBy = _blockedBy ?? "computer_closed";
            _memory.InstallingNow = null;
            // #626/#241 (Codex 8094849353, 8099293099; lead 8094892012 points 1-3): the clearance of InstallingNow and
            // a late sign-in hold are one pending write. If it cannot be saved, the disk still says an installation is
            // under way although none started: the storage problem is reported (never overwritten by `downloaded` the
            // same turn), and the write is tried again at every look before anything else (a restart before a save
            // succeeds stays the safe side: the old build then counts the marker as an interrupted attempt). The hold
            // start stays in the memory the retry writes, so recovery keeps the original start.
            if (blockedBy == "somebody_signed_in" &&
                (_memory.HeldBySignInBuild != manifest.Build || _memory.HeldBySignInSince is null))
            {
                _memory.HeldBySignInSince = now;
                _memory.HeldBySignInBuild = manifest.Build;
                _memory.Last = UpdateReport.Downloaded(now, manifest.Build);
            }
            if (!Save())
            {
                _savePending = true;
                ReportSaveProblem(now);
            }
            WaitWhileNotAllowed(blockedBy);
            return;
        }
        if (outcome == InstallOutcome.RebootRequired)
        {
            // 3010: the update waits for the restart. No "installed" to the parent, no try used, one log line.
            _memory.InstallingNow = null;
            _memory.RebootPending = new UpdateMemory.RebootWaiting { Build = manifest.Build, Sha256 = manifest.Sha256 };
            ClearSignInHold();
            _env.Store.DeletePackage(manifest.Sha256);
            _heldSha = null;
            // #626 (Codex 8094906836; lead 8094927024): the RebootPending mark may not be written. The Failed mark is
            // retried at every look before the early return; should the disk keep the older InstallingNow mark
            // instead, Started() now requires all three builds before it reports installed from it.
            if (!Save())
            {
                _savePending = true;
                ReportSaveProblem(_env.Now());
            }
            _env.Log($"event=update_reboot_required build={manifest.Build}");
            return;
        }
        _memory.InstallingNow = null;
        _env.Store.DeletePackage(manifest.Sha256);
        _heldSha = null;
        Fail(UpdateProblem.InstallerFailed, _env.Now());
    }

    /// <summary>
    /// #626/#241 (Codex 8094849353, 8094906836; lead 8094892012 point 1, 8094927024): a marker write that failed is
    /// tried again before anything else is asked, downloaded or returned on. False while it still cannot be written.
    /// </summary>
    private bool RetryPendingSave()
    {
        // #241 (lead 8100127386; Codex 8100255630): a successful retry puts back the report that belongs to the state
        // being written — `downloaded` while held or closed, `waiting_for_restart` for the build a restart waits on
        // (what #2369 reports) — never the solved `storage` failure. A failed retry leaves `storage` as the report.
        // Mutants: keep the saved `Last` (storage reported until something else changes it); report a newer build
        // instead of the waiting one; lose the hold start or count a try.
        var before = _memory.Last;
        PutBackReport(_env.Now());
        if (!Save())
        {
            _memory.Last = before;
            return false;
        }
        _savePending = false;
        _saveProblemLogged = false;
        return true;
    }

    /// <summary>#241 (lead 8100127386): the report that belongs to the state a pending write restores.</summary>
    private void PutBackReport(DateTimeOffset now)
    {
        if (_memory.RebootPending is { } waiting)
        {
            _memory.Last = UpdateReport.WaitingForRestart(now, waiting.Build);
        }
        else if (_memory.HeldBySignInSince is { } since && _memory.HeldBySignInBuild is { } held)
        {
            _memory.Last = now - since >= HeldBySignInBecomesWaiting
                ? UpdateReport.WaitingForRestart(now, held)
                : UpdateReport.Downloaded(now, held);
        }
        else if (_memory.NewestBuild > 0)
        {
            _memory.Last = UpdateReport.Downloaded(now, _memory.NewestBuild);
        }
    }

    /// <summary>The storage problem while a marker still cannot be written: reported as `storage`, one log line per streak.</summary>
    private void ReportSaveProblem(DateTimeOffset now)
    {
        var failedBuild = _memory.NewestBuild > 0 ? _memory.NewestBuild : (int?)null;
        _memory.Last = UpdateReport.Failed(now, UpdateProblem.Storage, failedBuild);
        if (_saveProblemLogged) return;
        _saveProblemLogged = true;
        _env.Log("event=update_save_failed reason=storage");
    }

    /// <summary>#241: the one answer; an answer that cannot be read counts as closed.</summary>
    private bool ComputerClosedNow()
    {
        try
        {
            return _env.IsComputerClosed();
        }
        catch (Exception)
        {
            return true;
        }
    }

    /// <summary>#626: is somebody signed in right now? A throw counts as signed in.</summary>
    private bool SomebodySignedInNow()
    {
        try
        {
            return _env.IsSomebodySignedIn();
        }
        catch (Exception)
        {
            return true;
        }
    }

    /// <summary>
    /// What the updater asks before anything is started and the installer asks right before msiexec: closed, or
    /// somebody signed in — one answer, a throw is yes. <see cref="_blockedBy"/> keeps which of the two it was, for
    /// the one log line (it asks nothing a second time).
    /// </summary>
    private bool NotAllowedNow()
    {
        if (ComputerClosedNow())
        {
            _blockedBy = "computer_closed";
            return true;
        }
        if (SomebodySignedInNow())
        {
            _blockedBy = "somebody_signed_in";
            return true;
        }
        return false;
    }

    /// <summary>One log line when the update starts waiting (closed, or somebody signed in), not one every minute.</summary>
    private void WaitWhileNotAllowed(string reason)
    {
        if (_waitingReason == reason) return;
        _waitingReason = reason;
        _env.Log($"event=update_waiting reason={reason}");
    }

    private static readonly TimeSpan HeldBySignInBecomesWaiting = TimeSpan.FromDays(3);

    /// <summary>
    /// #241 (lead 8098112970, 8098234719): the ready build was held because somebody was signed in (or a session could
    /// not be read). The count starts when this build was first held and runs until it is installed or replaced; a
    /// moment with nobody signed in in which it did not install does not set it back. After three days the report
    /// becomes `waiting_for_restart` for that build — what the parent has to do — with one log line, and the updater
    /// keeps looking: a restart begins with nobody signed in, and the next look installs.
    /// Mutants: counting from the first downloaded copy; resetting the count on a closed-only look; stopping the
    /// installs after the report changed; reporting a reason other than signed-in after three days.
    /// </summary>
    private void HoldForSignIn(DateTimeOffset now, int build)
    {
        if (_memory.HeldBySignInBuild != build || _memory.HeldBySignInSince is null)
        {
            _memory.HeldBySignInSince = now;
            _memory.HeldBySignInBuild = build;
            _memory.Last = UpdateReport.Downloaded(now, build);
            Save();
            return;
        }
        if (now - _memory.HeldBySignInSince.Value < HeldBySignInBecomesWaiting) return;
        if (_memory.Last is { Result: "waiting_for_restart" } held && held.Build == build) return;
        _memory.Last = UpdateReport.WaitingForRestart(now, build);
        Save();
        _env.Log($"event=update_held_signed_in build={build}");
    }

    /// <summary>#241 (lead 8098234719): the count ends when that build is installed or replaced.</summary>
    private void ClearSignInHold()
    {
        _memory.HeldBySignInSince = null;
        _memory.HeldBySignInBuild = null;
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
        // #241 (lead 8100297407 point 2): the two sign-in hold values come back too when an unsaved take is undone.
        _memory.HeldBySignInSince = copy.HeldBySignInSince;
        _memory.HeldBySignInBuild = copy.HeldBySignInBuild;
    }

    private static bool Same(UpdateMemory a, UpdateMemory b) =>
        a.FirstSeen == b.FirstSeen && a.LastTry == b.LastTry && a.HeldBySignInSince == b.HeldBySignInSince;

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

    /// <summary>The last exception Save or Load met, for tests and logs (never a secret).</summary>
    public Exception? LastError { get; private set; }

    public UpdateMemory Load()
    {
        try
        {
            SecureDirectory();
            var path = StatePath;
            if (!File.Exists(path)) return new UpdateMemory();
            return JsonSerializer.Deserialize<UpdateMemory>(File.ReadAllText(path), JsonOptions) ?? new UpdateMemory();
        }
        catch (Exception ex) when (ex is IOException or SystemException or JsonException or UnauthorizedAccessException)
        {
            LastError = ex;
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
