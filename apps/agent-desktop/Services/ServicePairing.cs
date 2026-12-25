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
    private readonly Claim _claim;
    private readonly SemaphoreSlim _onePairing = new(1, 1);
    private readonly object _file = new();

    /// <summary>Starts the paired part of the service.</summary>
    public Func<int, CancellationToken, Task> Paired { get; }

    public ServicePairing(string exeDir, bool allowEnvironmentOverrides, Func<int, CancellationToken, Task> paired,
        ILogger<ServicePairing> log) : this(exeDir, allowEnvironmentOverrides, paired, log, null) { }

    internal ServicePairing(string exeDir, bool allowEnvironmentOverrides, Func<int, CancellationToken, Task> paired,
        ILogger log, Claim? claim)
    {
        _exeDir = exeDir;
        _allowEnvironmentOverrides = allowEnvironmentOverrides;
        Paired = paired;
        _log = log;
        _claim = claim ?? ((code, pin, account, onWaiting, ct) => PairingService.ClaimAsync(AgentConfig.ProductionApiBase, code,
            parentPin: pin, onWaiting: onWaiting, ct: ct, account: account));
    }

    public TrayMessage State()
    {
        var config = Read();
        return TrayMessages.State(paired: config is not null, pinSet: ParentPinPolicy.IsStoredHash(config?.ParentPin));
    }

    public bool CheckPin(string entered) => ParentPinPolicy.Matches(Read()?.ParentPin, entered);

    /// <summary>
    /// Pairs a computer that has no pairing. One that has is never paired again from here: that would take it away from its
    /// parent, and whoever sits at the keyboard may ask.
    /// </summary>
    public async Task<PairingAnswer> PairAsync(int sessionId, string code, string pin, bool administrator, Action onWaiting,
        CancellationToken cancellationToken)
    {
        if (!await _onePairing.WaitAsync(0, cancellationToken)) return new PairingAnswer(PairingStatus.code_in_use);
        try
        {
            if (Read() is not null) return new PairingAnswer(PairingStatus.paired);
            var config = await _claim(code, pin, new ReportedAccount(administrator), onWaiting, cancellationToken);
            if (config is null) return new PairingAnswer(PairingStatus.rejected);
            lock (_file) config.Save(_exeDir);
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
