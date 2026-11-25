namespace FamilyShield.Agent.Services;

public sealed record FirewallRuleSpec(
    string ProviderName,
    Guid ProviderKey,
    Guid SubLayerKey,
    string AllowedServicePath,
    IReadOnlyList<ushort> BlockedPorts);

public interface IFirewallBackend
{
    void Apply(FirewallRuleSpec spec);
    bool IsEnforced(FirewallRuleSpec spec);
    void Remove(FirewallRuleSpec spec);
}

public sealed class WindowsFirewallManager
{
    public static readonly Guid ProviderKey = new("8F2C6B5E-7A4D-4E19-9D31-5B6E2F9A4C01");
    public static readonly Guid SubLayerKey = new("8F2C6B5E-7A4D-4E19-9D31-5B6E2F9A4C02");
    public static readonly IReadOnlyList<ushort> BlockedPorts = [53, 853];

    public WindowsFirewallManager(IFirewallBackend backend, string serviceExecutablePath)
    {
    }

    public FirewallRuleSpec BuildSpec() => throw new NotImplementedException();
    public void Apply() => throw new NotImplementedException();
    public bool HasDrift() => throw new NotImplementedException();
    public void Remove() => throw new NotImplementedException();
}
