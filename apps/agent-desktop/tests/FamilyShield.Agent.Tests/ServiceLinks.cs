using FamilyShield.Agent.Services;

namespace FamilyShield.Agent.Tests;

/// <summary>The tray's link after the service has said its first word.</summary>
internal static class ServiceLinks
{
    public static ServiceLink Told(bool pinSet, bool paired = true)
    {
        var link = new ServiceLink(pairingFileExists: paired);
        link.Handle(TrayMessages.State(paired, pinSet));
        return link;
    }
}
