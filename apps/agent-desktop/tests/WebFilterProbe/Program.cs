using FamilyShield.Agent.Services;
using Microsoft.Extensions.Logging.Abstractions;

// #624, only for run-windows-web-filter.ps1 on a disposable runner: writes a family's rules into the service's own
// store, as if the server had sent them. Arguments: <agent.db> <enrollment id> <blocked,sites> <allowed,sites>
if (args.Length != 4) return 64;
using var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, args[0], Path.Combine(Path.GetTempPath(), "osra-probe-status.json"));
store.Initialize();
if (store.CommittedEnrollmentId() != args[1]) store.CommitEnrollmentBoundary(args[1], hasFractionalCarry: false);
store.Sync(new RuleSetDto
{
    WebFilter = new WebFilterRuleDto
    {
        BlockedDomains = [.. args[2].Split(',', StringSplitOptions.RemoveEmptyEntries)],
        AllowedDomains = [.. args[3].Split(',', StringSplitOptions.RemoveEmptyEntries)],
        SafeSearchEnforced = true,
    },
});
Console.WriteLine("OSRA_RULES_WRITTEN");
return 0;
