namespace FamilyShield.Agent.Services;

public sealed record BrowserPolicySettings(bool DisableDoH, bool ForceSafeSearch, string YoutubeRestrictedMode);

public interface IRegistryBackend
{
    object? GetValue(string subKeyPath, string valueName);
    void SetStringValue(string subKeyPath, string valueName, string value);
    void SetDwordValue(string subKeyPath, string valueName, int value);
    void DeleteValue(string subKeyPath, string valueName);
    void DeleteSubKeyIfEmpty(string subKeyPath);
}

public sealed class BrowserPolicyManager
{
    public const string ChromePolicyPath = @"SOFTWARE\Policies\Google\Chrome";
    public const string EdgePolicyPath = @"SOFTWARE\Policies\Microsoft\Edge";
    public const string FirefoxDohPolicyPath = @"SOFTWARE\Policies\Mozilla\Firefox\DNSOverHTTPS";

    public BrowserPolicyManager(IRegistryBackend registry)
    {
    }

    public void Apply(BrowserPolicySettings settings) => throw new NotImplementedException();
    public bool HasDrift(BrowserPolicySettings settings) => throw new NotImplementedException();
    public void Remove() => throw new NotImplementedException();
}
