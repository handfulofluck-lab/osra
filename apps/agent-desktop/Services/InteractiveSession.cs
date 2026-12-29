namespace FamilyShield.Agent.Services;

public sealed record InteractiveSession(int SessionId, string UserSid, bool IsActive);

public interface IInteractiveSessionSource
{
    IReadOnlyList<InteractiveSession> List();
}

public interface ITrayProcess : IDisposable
{
    bool HasExited { get; }
    int ProcessId { get; }

    /// <summary>Ends the program at once, also when it hangs.</summary>
    void End() { }
}

public interface ITrayProcessRegistry
{
    int? ProcessIdForSession(int sessionId);

    /// <summary>Ends a tray that doesn't move any more, and starts it again.</summary>
    void Restart(int sessionId) { }
}

public interface ITrayLauncher
{
    ITrayProcess StartInstalledTray(InteractiveSession session);
}

public interface ITrayProcessDiscovery
{
    ITrayProcess? FindInstalledTray(InteractiveSession session);
}
