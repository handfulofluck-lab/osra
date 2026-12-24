using System.Text.Json;
using FamilyShield.Agent.Services;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #1722 review (Codex 7692332593): a per-user inventory larger than one pipe frame must still travel
/// whole, and an interrupted transfer must never be applied.
/// </summary>
public sealed class UserInstallTransferTests
{
    private static IReadOnlyList<InstalledApp> LargeInventory(int count)
    {
        var apps = new List<InstalledApp>(count);
        for (var i = 0; i < count; i++)
        {
            var id = $"{{pkg-{i:D4}-{new string('x', 48)}}}";
            var label = $"Application number {i:D4} {new string('y', 40)}";
            var exe = $@"C:\Users\child\AppData\Local\Programs\App{i:D4}\app.exe";
            apps.Add(new InstalledApp(id, label, exe));
        }
        return apps;
    }

    private static JsonElement Payload(string transferId, int part, int parts, int session, string at, IReadOnlyList<InstalledApp> apps) =>
        JsonSerializer.SerializeToElement(new
        {
            transferId,
            part,
            parts,
            apps = apps.Select(app => new { id = app.Id, label = app.Label, exe = app.InstallPath }).ToList(),
            at,
            session,
        });

    [Fact]
    public async Task ALargeInventoryTravelsTheRealWireInBoundedFramesAndReassemblesWhole()
    {
        // 2,000 entries at realistic lengths: one frame cannot carry it (Codex measured 157,830 bytes for
        // the max-bound payload). Mutant: no chunking - WriteAsync throws "Tray frame exceeds the size
        // bound" on the first part and nothing is delivered.
        var inventory = LargeInventory(2000);
        var chunks = UserInstallChunker.Split(inventory);
        Assert.True(chunks.Count > 1);
        Assert.Equal(inventory.Count, chunks.Sum(chunk => chunk.Count));

        var assembler = new UserInstallAssembler();
        UserInstallsComplete? complete = null;
        for (var part = 0; part < chunks.Count; part++)
        {
            var payload = Payload("t-large", part, chunks.Count, 3, "2026-12-14T09:00:00Z", chunks[part]);
            await using var stream = new MemoryStream();
            await TrayProtocol.WriteAsync(stream, new TrayMessage(TrayMessageKind.user_installs, payload), TrayDirection.ToService);
            Assert.InRange(stream.Length - 4, 1L, (long)TrayProtocol.MaxFrameBytes);

            stream.Position = 0;
            var read = await TrayProtocol.ReadAsync(stream, TrayDirection.ToService);
            Assert.Equal(TrayMessageKind.user_installs, read.Kind);
            var body = read.Payload!.Value;
            var apps = body.GetProperty("apps").EnumerateArray()
                .Select(entry => new InstalledApp(
                    entry.GetProperty("id").GetString()!,
                    entry.GetProperty("label").GetString()!,
                    entry.GetProperty("exe").GetString()))
                .ToList();
            complete = assembler.Add(
                body.GetProperty("transferId").GetString(),
                body.GetProperty("part").GetInt32(),
                body.GetProperty("parts").GetInt32(),
                body.GetProperty("session").GetInt32(),
                DateTimeOffset.Parse(body.GetProperty("at").GetString()!),
                apps);
        }

        Assert.NotNull(complete);
        Assert.Equal(3, complete!.Session);
        Assert.Equal(2000, complete.Apps.Count);
        Assert.Equal(inventory.Select(app => app.Id), complete.Apps.Select(app => app.Id));
        Assert.Equal(inventory.Select(app => app.Label), complete.Apps.Select(app => app.Label));
    }

    [Fact]
    public void AnInterruptedTransferIsNeverAppliedAndTheNextCompleteTransferIs()
    {
        // Mutant: apply each part as it arrives. Then the half-delivered list would replace the stored
        // snapshot and every id it had not reached yet would look uninstalled.
        var at = new DateTimeOffset(2026, 12, 14, 9, 0, 0, TimeSpan.Zero);
        var assembler = new UserInstallAssembler();
        var a = new[] { new InstalledApp("{a1}", "A1") };
        var b = new[] { new InstalledApp("{b1}", "B1"), new InstalledApp("{b2}", "B2") };

        Assert.Null(assembler.Add("transfer-a", 0, 3, 1, at, a));
        Assert.Null(assembler.Add("transfer-a", 1, 3, 1, at, a));

        // The transfer is abandoned (tray restarted, tick fired again): a fresh complete snapshot lands.
        var complete = assembler.Add("transfer-b", 0, 1, 1, at, b);
        Assert.NotNull(complete);
        Assert.Equal(new[] { "{b1}", "{b2}" }, complete!.Apps.Select(app => app.Id));
        Assert.DoesNotContain(complete.Apps, app => app.Id == "{a1}");

        // The abandoned parts arriving late cannot complete anything on their own.
        Assert.Null(assembler.Add("transfer-a", 2, 3, 1, at, a));
    }

    [Fact]
    public void AnExactDuplicatePartIsIdempotentAndAConflictingOneDropsTheTransfer()
    {
        // Duplicate delivery is normal on a retried transfer; a *different* body for the same part index
        // means the two sides disagree, and stitching them would mix two snapshots.
        var at = new DateTimeOffset(2026, 12, 14, 9, 0, 0, TimeSpan.Zero);
        var assembler = new UserInstallAssembler();
        var p0 = new[] { new InstalledApp("{a1}", "A1") };
        var p1 = new[] { new InstalledApp("{a2}", "A2") };

        Assert.Null(assembler.Add("t", 0, 2, 1, at, p0));
        Assert.Null(assembler.Add("t", 0, 2, 1, at, p0));   // exact duplicate: still waiting for part 1
        var complete = assembler.Add("t", 1, 2, 1, at, p1);
        Assert.NotNull(complete);
        Assert.Equal(2, complete!.Apps.Count);

        Assert.Null(assembler.Add("t2", 0, 2, 1, at, p0));
        Assert.Null(assembler.Add("t2", 0, 2, 1, at, new[] { new InstalledApp("{evil}", "Evil") }));
        Assert.Null(assembler.Add("t2", 1, 2, 1, at, p1));   // the transfer was dropped, not stitched
    }

    [Fact]
    public void ATransferOverTheTotalBoundIsDropped()
    {
        // Bound on the whole transfer, not just one part: parts add up.
        var at = new DateTimeOffset(2026, 12, 14, 9, 0, 0, TimeSpan.Zero);
        var assembler = new UserInstallAssembler();
        var big = LargeInventory(UserInstallAssembler.MaxTotalApps / 2 + 100);

        Assert.Null(assembler.Add("big", 0, 2, 1, at, big.Take(big.Count).ToList()));
        Assert.Null(assembler.Add("big", 1, 2, 1, at, big));
        // Dropped: the two parts no longer complete anything.
        Assert.Null(assembler.Add("big", 0, 2, 1, at, big));
        Assert.NotNull(assembler.Add("small", 0, 1, 1, at, new[] { new InstalledApp("{ok}", "OK") }));
    }

    [Fact]
    public void AnEmptyInventoryIsOneEmptyPart()
    {
        // "Nothing is installed" is a complete snapshot and must be sent as one, not as zero parts.
        var chunks = UserInstallChunker.Split(Array.Empty<InstalledApp>());
        var only = Assert.Single(chunks);
        Assert.Empty(only);
    }
}
