using System.Text.Json;

namespace FamilyShield.Agent.Services;

/// <summary>What the service says about a PIN. Only <see cref="Right"/> opens anything.</summary>
public enum PinAnswer
{
    NoAnswer,
    Wrong,
    Right,

    /// <summary>Too many wrong ones. No PIN is checked now, the right one included.</summary>
    Wait,

    /// <summary>The tries cannot be counted, so no PIN is checked.</summary>
    CannotCheck,
}

/// <param name="Minutes">Only for <see cref="PinAnswer.Wait"/>, rounded up.</param>
public readonly record struct PinReply(PinAnswer Answer, int Minutes = 0)
{
    public static implicit operator PinReply(PinAnswer answer) => new(answer);
}

/// <summary>What the service says about a pairing. The names travel over the pipe; the tray chooses the words.</summary>
public enum PairingStatus
{
    /// <summary>Never sent: the tray's own word for a service that is not there.</summary>
    no_answer,
    waiting,
    paired,
    rejected,
    code_in_use,
    consent_required,
    declined,
    expired,
    failed,
}

public sealed record PairingAnswer(PairingStatus Status, string? Detail = null);

/// <summary>
/// #1133: what the tray knows and may ask. The pairing file belongs to the service, so the tray has no key, no token and no
/// PIN hash: it knows that the computer is paired and that a PIN is set, and it asks the service whether a PIN is right.
/// </summary>
public sealed class ServiceLink
{
    internal static readonly TimeSpan PinTimeout = TimeSpan.FromSeconds(10);

    private readonly object _gate = new();
    private readonly TaskCompletionSource _known = NewSignal();
    private readonly TaskCompletionSource _saysPaired = NewSignal();
    private (string Id, TaskCompletionSource<PinReply> Answer)? _pin;
    private string? _rightPin;
    private (string Id, TaskCompletionSource<bool> Answer)? _open;
    private (string Id, TaskCompletionSource<PairingAnswer> Answer, Action Waiting)? _pair;
    private volatile bool _pinSet;
    private volatile TrayMessages.PagePayload? _page;

    /// <param name="pairingFileExists">Everybody may see that the file is there; only the service may read it.</param>
    public ServiceLink(bool pairingFileExists) => PairingFileExists = pairingFileExists;

    public bool PairingFileExists { get; }

    /// <summary>The service's word, kept while the service is away.</summary>
    public bool PinSet => _pinSet;

    /// <summary>The page that the service has last called due, kept while the service is away; null before its first word.</summary>
    public PageDue? PageDue => _page?.Due;

    /// <summary>The service has said whether this computer is paired.</summary>
    public Task Known => _known.Task;

    /// <summary>The service has said that this computer is paired.</summary>
    public Task SaysPaired => _saysPaired.Task;

    /// <summary>Hands one question to a live connection. False when there is none; a question never waits for the next one.</summary>
    internal Func<TrayMessage, bool> Send = _ => false;

    /// <summary>For the parts of the tray that have nothing to do on a computer without pairing.</summary>
    public Task WhenPaired(CancellationToken cancellationToken) =>
        PairingFileExists ? Task.CompletedTask : SaysPaired.WaitAsync(cancellationToken);

    public Task<PinReply> CheckPinAsync(string entered) => CheckPinAsync(entered, PinTimeout);

    internal async Task<PinReply> CheckPinAsync(string entered, TimeSpan timeout)
    {
        var digits = ParentPinPolicy.NormalizeDigits(entered);
        if (!ParentPinPolicy.IsWellFormed(digits)) return PinAnswer.Wrong;
        var id = Guid.NewGuid().ToString("N");
        var answer = new TaskCompletionSource<PinReply>(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (_gate)
        {
            _pin?.Answer.TrySetResult(PinAnswer.NoAnswer);
            _pin = (id, answer);
            _rightPin = null;
        }
        if (!Send(TrayMessages.PinCheck(id, digits))) answer.TrySetResult(PinAnswer.NoAnswer);
        try
        {
            var reply = await answer.Task.WaitAsync(timeout);
            if (reply.Answer == PinAnswer.Right) lock (_gate) if (_pin?.Id == id) _rightPin = id;
            return reply;
        }
        catch (TimeoutException)
        {
            return PinAnswer.NoAnswer;
        }
        finally
        {
            lock (_gate) if (_pin?.Id == id) _pin = null; // an answer that comes later opens nothing
        }
    }

    /// <summary>
    /// osra#2248: how long the computer stays open, right after the right PIN on this connection. True once the service has
    /// stored it; only then may the page close.
    /// </summary>
    public async Task<bool> OpenAsync(PinOpenChoice choice)
    {
        string id;
        var answer = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (_gate)
        {
            if (_rightPin is not { } right) return false;
            (id, _rightPin) = (right, null);
            _open = (id, answer);
        }
        if (!Send(TrayMessages.PinOpen(id, choice))) return false;
        try
        {
            return await answer.Task.WaitAsync(PinTimeout);
        }
        catch (TimeoutException)
        {
            return false;
        }
    }

    /// <summary>Asks the service to pair this computer. It ends when the parent decides, or when the service goes away.</summary>
    public Task<PairingAnswer> PairAsync(string code, string pin, bool administrator, Action onWaiting)
    {
        var id = Guid.NewGuid().ToString("N");
        var answer = new TaskCompletionSource<PairingAnswer>(TaskCreationOptions.RunContinuationsAsynchronously);
        lock (_gate)
        {
            _pair?.Answer.TrySetResult(new PairingAnswer(PairingStatus.no_answer));
            _pair = (id, answer, onWaiting);
        }
        if (!Send(TrayMessages.Pair(id, code, pin, administrator)))
            answer.TrySetResult(new PairingAnswer(PairingStatus.no_answer));
        return answer.Task;
    }

    /// <summary>
    /// osra-security#241: the Windows account that the parent has chosen, right after the pairing in this window. Without a
    /// connection it isn't named, and the parent's app doesn't say that it is.
    /// </summary>
    /// <param name="sid">Null when the page was closed without a choice. The service then takes no name from here any more.</param>
    internal bool NameChildAccount(string? sid) =>
        Send(sid is null ? new TrayMessage(TrayMessageKind.child_account_skipped) : TrayMessages.ChildAccount(sid));

    /// <summary>True when the message was an answer or the state, and nobody else needs it.</summary>
    internal bool Handle(TrayMessage message)
    {
        switch (message.Kind)
        {
            case TrayMessageKind.state:
                var state = TrayMessages.Read<TrayMessages.StatePayload>(message);
                _pinSet = state.PinSet;
                if (state.Paired) _saysPaired.TrySetResult();
                _known.TrySetResult();
                return true;
            case TrayMessageKind.page_due:
                _page = TrayMessages.Read<TrayMessages.PagePayload>(message);
                return true;
            case TrayMessageKind.pin_result:
                var pin = TrayMessages.Read<TrayMessages.PinResultPayload>(message);
                lock (_gate)
                    if (_pin?.Id == pin.Id) _pin?.Answer.TrySetResult(new PinReply(pin.Answer, pin.Minutes));
                return true;
            case TrayMessageKind.pin_open_result:
                var opened = TrayMessages.Read<TrayMessages.PinOpenResultPayload>(message);
                lock (_gate)
                    if (_open?.Id == opened.Id) _open?.Answer.TrySetResult(opened.Opened);
                return true;
            case TrayMessageKind.pair_result:
                var pair = TrayMessages.Read<TrayMessages.PairResultPayload>(message);
                Action? waiting = null;
                lock (_gate)
                {
                    if (_pair?.Id != pair.Id) return true;
                    if (pair.Status == PairingStatus.waiting) waiting = _pair?.Waiting;
                    else _pair?.Answer.TrySetResult(new PairingAnswer(pair.Status, pair.Detail));
                }
                waiting?.Invoke();
                return true;
            default:
                return false;
        }
    }

    internal void Disconnected()
    {
        lock (_gate)
        {
            _pin?.Answer.TrySetResult(PinAnswer.NoAnswer);
            _open?.Answer.TrySetResult(false);
            _rightPin = null;
            _pair?.Answer.TrySetResult(new PairingAnswer(PairingStatus.no_answer));
        }
    }

    private static TaskCompletionSource NewSignal() => new(TaskCreationOptions.RunContinuationsAsynchronously);
}

/// <summary>The messages of #1133. Building and reading them in one place keeps both ends of the pipe the same.</summary>
internal static class TrayMessages
{
    private const int MaxDetailLength = 300;

    public static TrayMessage State(bool paired, bool pinSet) => Make(TrayMessageKind.state, new { paired, pinSet });

    public static TrayMessage Page(PageDue due) => Make(TrayMessageKind.page_due, new { due = due.ToString() });

    public static TrayMessage ChildAccount(string sid) => Make(TrayMessageKind.child_account, new { sid });

    public static TrayMessage PinCheck(string id, string entered) => Make(TrayMessageKind.pin_check, new { id, entered });

    public static TrayMessage PinResult(string id, PinReply reply) =>
        Make(TrayMessageKind.pin_result, new { id, answer = reply.Answer.ToString(), minutes = reply.Minutes });

    /// <param name="id">The one of the question whose answer was "right".</param>
    public static TrayMessage PinOpen(string id, PinOpenChoice choice) => Make(TrayMessageKind.pin_open, new { id, choice = choice.ToString() });

    public static TrayMessage PinOpenResult(string id, bool opened) => Make(TrayMessageKind.pin_open_result, new { id, opened });

    public static TrayMessage Pair(string id, string code, string entered, bool administrator) =>
        Make(TrayMessageKind.pair, new { id, code, entered, administrator });

    public static TrayMessage PairResult(string id, PairingAnswer answer) => Make(TrayMessageKind.pair_result, new
    {
        id,
        status = answer.Status.ToString(),
        detail = answer.Detail is { Length: > MaxDetailLength } detail ? detail[..MaxDetailLength] : answer.Detail,
    });

    public static T Read<T>(TrayMessage message) =>
        message.Payload!.Value.Deserialize<T>(TrayProtocol.JsonOptions) ?? throw new InvalidDataException("Empty tray payload.");

    /// <summary>Refuses anything that the other end would never send. Returns false for a kind that is not from #1133.</summary>
    public static bool Validate(TrayMessage message)
    {
        switch (message.Kind)
        {
            case TrayMessageKind.state:
                _ = Read<StatePayload>(message);
                return true;
            case TrayMessageKind.page_due:
                if (!Enum.IsDefined(Read<PagePayload>(message).Due)) throw new InvalidDataException("Unknown page.");
                return true;
            case TrayMessageKind.pin_check:
                var check = Read<PinCheckPayload>(message);
                RequireId(check.Id);
                if (!ParentPinPolicy.IsWellFormed(check.Entered)) throw new InvalidDataException("Invalid PIN question.");
                return true;
            case TrayMessageKind.pin_result:
                var reply = Read<PinResultPayload>(message);
                RequireId(reply.Id);
                if (reply.Answer == PinAnswer.NoAnswer || !Enum.IsDefined(reply.Answer) || reply.Minutes is < 0 or > 60 ||
                    reply.Minutes > 0 != (reply.Answer == PinAnswer.Wait))
                    throw new InvalidDataException("Invalid answer about a PIN.");
                return true;
            case TrayMessageKind.pin_open:
                var open = Read<PinOpenPayload>(message);
                RequireId(open.Id);
                if (!Enum.IsDefined(open.Choice)) throw new InvalidDataException("Invalid choice after a PIN.");
                return true;
            case TrayMessageKind.pin_open_result:
                RequireId(Read<PinOpenResultPayload>(message).Id);
                return true;
            case TrayMessageKind.pair:
                var pair = Read<PairPayload>(message);
                RequireId(pair.Id);
                if (string.IsNullOrWhiteSpace(pair.Code) || pair.Code.Length > 32 || ParentPinPolicy.Validate(pair.Entered) is not null)
                    throw new InvalidDataException("Invalid pairing request.");
                return true;
            case TrayMessageKind.pair_result:
                var result = Read<PairResultPayload>(message);
                RequireId(result.Id);
                if (result.Status == PairingStatus.no_answer || result.Detail?.Length > MaxDetailLength)
                    throw new InvalidDataException("Invalid pairing answer.");
                return true;
            default:
                return false;
        }
    }

    private static TrayMessage Make(TrayMessageKind kind, object payload) => new(kind, JsonSerializer.SerializeToElement(payload));

    private static void RequireId(string? id)
    {
        if (!Guid.TryParseExact(id, "N", out _)) throw new InvalidDataException("Invalid question number.");
    }

    internal sealed class StatePayload
    {
        [System.Text.Json.Serialization.JsonRequired] public bool Paired { get; set; }
        [System.Text.Json.Serialization.JsonRequired] public bool PinSet { get; set; }
    }

    internal sealed class PagePayload
    {
        [System.Text.Json.Serialization.JsonRequired] public PageDue Due { get; set; }
    }

    internal sealed class PinCheckPayload
    {
        public string? Id { get; set; }
        public string? Entered { get; set; }
    }

    internal sealed class PinResultPayload
    {
        public string? Id { get; set; }
        [System.Text.Json.Serialization.JsonRequired] public PinAnswer Answer { get; set; }
        [System.Text.Json.Serialization.JsonRequired] public int Minutes { get; set; }
    }

    internal sealed class PinOpenPayload
    {
        public string? Id { get; set; }
        [System.Text.Json.Serialization.JsonRequired] public PinOpenChoice Choice { get; set; }
    }

    internal sealed class PinOpenResultPayload
    {
        public string? Id { get; set; }
        [System.Text.Json.Serialization.JsonRequired] public bool Opened { get; set; }
    }

    internal sealed class PairPayload
    {
        public string? Id { get; set; }
        public string? Code { get; set; }
        public string? Entered { get; set; }
        [System.Text.Json.Serialization.JsonRequired] public bool Administrator { get; set; }
    }

    internal sealed class PairResultPayload
    {
        public string? Id { get; set; }
        [System.Text.Json.Serialization.JsonRequired] public PairingStatus Status { get; set; }
        public string? Detail { get; set; }
    }
}
