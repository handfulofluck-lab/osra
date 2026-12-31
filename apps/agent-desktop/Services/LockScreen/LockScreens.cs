namespace FamilyShield.Agent.Services;

/// <summary>Why the service wants a lock page. The words are chosen where the person's language is known.</summary>
internal enum PageReason
{
    Locked,
    Paused,
    WoundDown,

    /// <summary>The service's own rules say that it is bedtime.</summary>
    Bedtime,

    /// <summary>The service's own count says that the time of the day is used up.</summary>
    UsedUp,
}

internal enum ScreenState
{
    /// <summary>There is none, so the tray's page on the ordinary desktop is the one that counts.</summary>
    None,

    /// <summary>It is on its way, and nothing is confirmed meanwhile.</summary>
    Starting,

    InFront,
    NotInFront,

    /// <summary>Windows shows its own page, such as the sign-in.</summary>
    WindowsOwn,
}

/// <summary>The lock pages that lie on a desktop of their own, one for each signed-in person.</summary>
internal interface ILockScreens
{
    ScreenState StateOf(int sessionId);

    /// <summary>Another program keeps taking the page away, for short moments that add up.</summary>
    bool IsDisturbed(int sessionId);

    /// <summary>The answer to an SOS, also to one whose keys reached the tray.</summary>
    void SosResult(int sessionId, bool accepted);
}
