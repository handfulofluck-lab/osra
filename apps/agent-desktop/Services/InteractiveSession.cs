namespace FamilyShield.Agent.Services;

public sealed record InteractiveSession(int SessionId, string UserSid, bool IsActive);

public interface IInteractiveSessionSource
{
    IReadOnlyList<InteractiveSession> List();

    /// <summary>
    /// #626 / osra#241 (lead 8093386387 point 1; Windows thread 8093484448): is somebody signed in at the computer right
    /// now? Every session with a user counts, whatever its state — in front, locked, in the background, over Remote
    /// Desktop; session 0 and the empty sign-in page do not. A reading that fails, or a session that cannot be read,
    /// counts as signed in. The updater and the Windows thread's hold ask this one question.
    /// </summary>
    bool AnybodySignedIn();
}

public interface ITrayProcess : IDisposable
{
    bool HasExited { get; }
    int ProcessId { get; }
}

public interface ITrayProcessRegistry
{
    int? ProcessIdForSession(int sessionId);
}

public interface ITrayLauncher
{
    ITrayProcess StartInstalledTray(InteractiveSession session);
}

public interface ITrayProcessDiscovery
{
    ITrayProcess? FindInstalledTray(InteractiveSession session);
}
