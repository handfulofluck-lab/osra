namespace FamilyShield.Agent.Services;

/// <summary>Loads a paired identity and commits its enrollment boundary before any paired host starts.</summary>
public sealed class EnrollmentStartupGate(
    LocalRuleStore store,
    string exeDir,
    bool allowEnvironmentOverrides)
{
    public AgentConfig? LoadForTransition()
    {
        var config = AgentConfig.Load(exeDir, allowEnvironmentOverrides);
        if (config is null) return null;
        if (!string.IsNullOrWhiteSpace(config.LocalEnrollmentId)) return config;

        if (allowEnvironmentOverrides && !File.Exists(Path.Combine(exeDir, AgentConfig.FileName)))
        {
            var identity = System.Text.Encoding.UTF8.GetBytes($"{config.DeviceId}\n{config.ChildId}");
            var hash = System.Security.Cryptography.SHA256.HashData(identity);
            config.LocalEnrollmentId = new Guid(hash[..16]).ToString();
            return config;
        }

        var enrollmentId = store.GetOrCreateEnrollmentUpgradeIntent(Guid.NewGuid().ToString("N")) ??
                           Guid.NewGuid().ToString("N");
        config.LocalEnrollmentId = enrollmentId;
        config.Save(exeDir);
        var readback = AgentConfig.Load(exeDir, allowEnvironmentOverrides);
        if (readback is null || !string.Equals(readback.LocalEnrollmentId, enrollmentId, StringComparison.Ordinal) ||
            !string.Equals(readback.DeviceId, config.DeviceId, StringComparison.Ordinal))
        {
            throw new IOException("Could not verify the persisted enrollment identity");
        }
        return readback;
    }

    public EnrollmentBoundaryResult Commit(AgentConfig config, bool hasFractionalCarry = false)
    {
        if (string.IsNullOrWhiteSpace(config.LocalEnrollmentId))
            throw new InvalidOperationException("The loaded enrollment identity has no local ID");
        return store.CommitEnrollmentBoundary(config.LocalEnrollmentId, hasFractionalCarry);
    }

    public AgentConfig? LoadAndCommit()
    {
        var config = LoadForTransition();
        if (config is null) return null;
        Commit(config);
        return config;
    }
}
