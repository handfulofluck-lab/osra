namespace FamilyShield.Agent.Services;

public interface IDnsFilterController
{
    bool IsRunning { get; }
    void ReconcilePolicies();
    IReadOnlyList<string> CheckAndHealTamper();
    void RunUninstallCleanup();
}
