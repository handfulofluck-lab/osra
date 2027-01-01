namespace FamilyShield.Agent.Services;

/// <summary>
/// #624: how often a service has started since the rules for an update were set, without a filter that answered. The count in
/// <see cref="WebFilterService"/> goes with its process, so a new version that crashes at each start would never reach two
/// failures there, and the computer would stay without internet. This one stays, in a key that only administrators may read
/// and write. Two starts may fail; the third gives the internet back before it does anything else, because Windows tries
/// three more times after a crash and then no more.
/// </summary>
internal sealed class UpdateStarts(IMachineRegistry registry)
{
    internal const string KeyPath = @"HKLM\SOFTWARE\OSRA\WebFilter";
    internal const string ValueName = "UpdateStarts";
    internal const int Opens = 3;

    /// <summary>Before the rules are set, so that they never stand without a count.</summary>
    public void Begin() => registry.Set(KeyPath, ValueName, 0);

    /// <summary>One more start. True when this one has to end the rules.</summary>
    public bool Count()
    {
        if (registry.Get(KeyPath, ValueName) is not { } before) return false; // no update
        var starts = before is int number ? number + 1 : Opens;
        registry.Set(KeyPath, ValueName, starts);
        return starts >= Opens;
    }

    public bool TooMany => registry.Get(KeyPath, ValueName) is { } value && value is not (int and < Opens);

    /// <summary>The rules are gone. False when the count could not be taken away; then somebody has to try again.</summary>
    public bool Forget()
    {
        try
        {
            if (registry.Get(KeyPath, ValueName) is not null) registry.Delete(KeyPath, ValueName);
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }
}
