using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// Pins the active (post-#608) user-visible data folder to OSRA for the production consumers, so a
/// regression back to the legacy folder name fails here rather than silently at runtime.
/// </summary>
public sealed class DataFolderTests
{
    private static string LocalAppData =>
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);

    [Fact]
    public void DefaultPathIsLocalAppDataOsra()
    {
        Assert.Equal(Path.Combine(LocalAppData, "OSRA"), DataFolder.DefaultPath);
    }

    // Mutants: leave a store in the account's folder, or a part of it; take something else along; fail without a folder.
    [Fact]
    public void OnlyTheStoreLeavesTheAccountsFolder()
    {
        var folder = Path.Combine(Path.GetTempPath(), "osra-account-folder", Guid.NewGuid().ToString("N"));
        DataFolder.RemoveAccountsStore(folder);
        Directory.CreateDirectory(folder);
        try
        {
            foreach (var name in new[] { "agent.db", "agent.db-journal", "agent.db-wal", "agent.db-shm", "status.json", "other.txt" })
                File.WriteAllText(Path.Combine(folder, name), "old-list.example");
            DataFolder.RemoveAccountsStore(folder);
            Assert.Equal(["other.txt"], Directory.GetFiles(folder).Select(Path.GetFileName));
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    [Fact]
    public void StatusFileLivesUnderOsra()
    {
        Assert.Equal(Path.Combine(LocalAppData, "OSRA", "status.json"), AgentStatus.DefaultPath);
    }

    [Fact]
    public void RuleDatabaseLivesUnderOsra()
    {
        Assert.Equal(Path.Combine(LocalAppData, "OSRA", "agent.db"), LocalRuleStore.DefaultDbPath);
    }
}
