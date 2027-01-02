namespace FamilyShield.Agent.Services;

/// <summary>
/// #1133: the service's side of the pairing file. The service alone pairs the computer, writes the file, and says whether a
/// PIN is right. A tray gets a yes or a no, never what the file holds.
/// </summary>
public sealed class ServicePairing
{
    internal delegate Task<AgentConfig?> Claim(string code, string pin, IAccountIdentity account, Action onWaiting, CancellationToken cancellationToken);

    private readonly string _exeDir;
    private readonly bool _allowEnvironmentOverrides;
    private readonly ILogger _log;
    private readonly PinTries _tries;
    private readonly Claim _claim;
    private readonly SemaphoreSlim _onePairing = new(1, 1);
    private readonly object _file = new();
    private volatile TrayMessage? _pairedState;
    private volatile string? _pairing;
    private volatile bool _damaged;

    /// <summary>Where the code is claimed. A Release build knows only one address, whatever the environment says.</summary>
    internal string ApiBase { get; }

    /// <summary>Starts the paired part of the service.</summary>
    public Func<int, CancellationToken, Task> Paired { get; }

    public ServicePairing(string exeDir, bool allowEnvironmentOverrides, Func<int, CancellationToken, Task> paired,
        PinTries tries, ILogger<ServicePairing> log) : this(exeDir, allowEnvironmentOverrides, paired, tries, log, null) { }

    internal ServicePairing(string exeDir, bool allowEnvironmentOverrides, Func<int, CancellationToken, Task> paired,
        PinTries tries, ILogger log, Claim? claim)
    {
        _exeDir = exeDir;
        _allowEnvironmentOverrides = allowEnvironmentOverrides;
        Paired = paired;
        _log = log;
        _tries = tries;
        ApiBase = AgentConfig.CreateUnpairedTransport(allowEnvironmentOverrides).ApiBase!;
        _claim = claim ?? ((code, pin, account, onWaiting, ct) => PairingService.ClaimAsync(ApiBase, code,
            parentPin: pin, onWaiting: onWaiting, ct: ct, account: account));
    }

    /// <summary>The pairing that <see cref="State"/> has last spoken of; null when the computer is not paired.</summary>
    internal string? Pairing => _pairing;

    /// <summary>
    /// The last look found the file and its copy damaged, and nothing is known from before. Only a new installation helps.
    /// </summary>
    internal bool NeedsParent => _damaged && _pairedState is null;

    /// <summary>
    /// What a tray may know. While the file cannot be read, the last known pairing stays; null when there is none, and then
    /// nobody may be told "not paired" or "no PIN".
    /// </summary>
    public TrayMessage? State()
    {
        try
        {
            return Say(Read());
        }
        catch (PairingFileException ex)
        {
            _log.LogWarning("{Reason} The last known state stays", ex.Message);
            _damaged = ex.Damaged;
            return _pairedState;
        }
    }

    /// <summary>True when the service knows for certain that a parent PIN is set. A lock that no PIN opens must not arm.</summary>
    internal bool PinIsSet() => (_pairedState ?? State()) is { } state && TrayMessages.Read<TrayMessages.StatePayload>(state).PinSet;

    private TrayMessage Say(AgentConfig? config)
    {
        var state = TrayMessages.State(paired: config is not null, pinSet: ParentPinPolicy.IsStoredHash(config?.ParentPin));
        _damaged = false;
        _pairedState = config is null ? null : state;
        _pairing = config?.LocalEnrollmentId;
        return state;
    }

    /// <summary>The only way to check a PIN on this computer, so every page shares one count.</summary>
    public PinReply CheckPin(string entered)
    {
        string? stored;
        try
        {
            stored = Read()?.ParentPin;
        }
        catch (PairingFileException ex)
        {
            _log.LogWarning("{Reason} So no PIN is checked", ex.Message);
            return PinAnswer.CannotCheck;
        }
        // Without a PIN there is nothing to try.
        if (stored is null || !ParentPinPolicy.IsStoredHash(stored)) return PinAnswer.Wrong;
        return _tries.Check(() => ParentPinPolicy.Matches(stored, entered));
    }

    /// <summary>
    /// Pairs a computer that has no pairing. One that has is never paired again from here: that would take it away from its
    /// parent, and whoever sits at the keyboard may ask. <paramref name="onStored"/> runs when the file is written and before
    /// the paired part starts, because a Lock can come as soon as that runs, and a tray that knows no PIN doesn't show it.
    /// </summary>
    public async Task<PairingAnswer> PairAsync(int sessionId, string code, string pin, bool administrator, Action onWaiting,
        CancellationToken cancellationToken, Action? onStored = null)
    {
        if (!await _onePairing.WaitAsync(0, cancellationToken)) return new PairingAnswer(PairingStatus.code_in_use);
        try
        {
            if (Read() is not null) return new PairingAnswer(PairingStatus.paired);
            var config = await _claim(code, pin, new ReportedAccount(administrator), onWaiting, cancellationToken);
            if (config is null) return new PairingAnswer(PairingStatus.rejected);
            lock (_file) config.Save(_exeDir);
            Say(config);
        }
        catch (PairingFileException ex)
        {
            // There may be a parent already.
            _log.LogError(ex, "Pairing refused");
            return new PairingAnswer(PairingStatus.failed);
        }
        catch (PairingRefusedException ex)
        {
            return new PairingAnswer(ex.Reason);
        }
        catch (Exception ex) when (ex is not OperationCanceledException || !cancellationToken.IsCancellationRequested)
        {
            _log.LogWarning(ex, "Pairing failed");
            return new PairingAnswer(PairingStatus.failed, ex.Message);
        }
        finally
        {
            _onePairing.Release();
        }

        try
        {
            _tries.Clear();
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "The count of PIN tries from before this pairing could not be cleared");
        }
        try
        {
            onStored?.Invoke();
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "The trays could not be told that the computer is paired");
        }
        try
        {
            // Not the tray's token: closing the window must not stop what the parent has just allowed.
            await Paired(sessionId, CancellationToken.None);
        }
        catch (Exception ex)
        {
            _log.LogError(ex, "The computer is paired, but its protection has not started yet; the service tries again");
        }
        return new PairingAnswer(PairingStatus.paired);
    }

    private AgentConfig? Read()
    {
        lock (_file) return AgentConfig.Load(_exeDir, _allowEnvironmentOverrides);
    }

    private sealed class ReportedAccount(bool administrator) : IAccountIdentity
    {
        public string UserSid => "";
        public bool IsAdministrator => administrator;
    }
}
