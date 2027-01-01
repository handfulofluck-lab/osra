using System.Globalization;
using System.Text;
using System.Text.Json;
using FamilyShield.Agent.Services;
using FamilyShield.Agent.Services.Update;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>#626 / ADR-0041 D4: signed Windows self-update. Each row names the mutant it catches.</summary>
public sealed class WindowsUpdate626Tests
{
    private const string SignerA = "aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11";
    private const string SignerB = "bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22";
    private static readonly DateTimeOffset Now = new(2026, 12, 25, 10, 0, 0, TimeSpan.Zero);

    private static UpdateChannel Production(params string[] signers) => new(
        new Dictionary<string, string> { ["m1"] = WindowsUpdate626Vectors.M1, ["m2"] = WindowsUpdate626Vectors.M2 },
        "/windows/", "production", signers.Length == 0 ? [SignerA] : signers);

    // MARK: Ed25519

    [Fact]
    public void Ed25519AcceptsTheRfc8032Vectors()
    {
        // Mutant: a verifier that accepts anything, or computes the wrong equation.
        (string Pub, string Message, string Sig)[] vectors =
        [
            ("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "",
                "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"),
            ("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", "72",
                "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"),
            ("fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025", "af82",
                "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a"),
        ];
        foreach (var (pub, message, sig) in vectors)
        {
            Assert.True(Ed25519.Verify(Convert.FromHexString(message), Convert.FromHexString(sig), Convert.FromHexString(pub)),
                pub);
        }
    }

    [Fact]
    public void Ed25519RefusesATamperedMessageSignatureOrKey()
    {
        // Mutant: verifying the wrong bytes, skipping the S range check, or accepting another key's signature.
        var json = WindowsUpdate626Vectors.ValidJson;
        var sig = WindowsUpdate626Vectors.ValidSig;
        var pub = Convert.FromHexString(WindowsUpdate626Vectors.M1);
        Assert.True(Ed25519.Verify(json, sig, pub));

        var otherMessage = json.ToArray();
        otherMessage[^2] ^= 0x01;
        Assert.False(Ed25519.Verify(otherMessage, sig, pub));

        var badR = sig.ToArray();
        badR[0] ^= 0x01;
        Assert.False(Ed25519.Verify(json, badR, pub));

        var badS = sig.ToArray();
        badS[63] ^= 0x01;
        Assert.False(Ed25519.Verify(json, badS, pub));

        var maxS = sig.ToArray();
        for (var i = 32; i < 64; i++) maxS[i] = 0xFF;
        Assert.False(Ed25519.Verify(json, maxS, pub));

        Assert.False(Ed25519.Verify(json, sig, Convert.FromHexString(WindowsUpdate626Vectors.M2)));
        Assert.False(Ed25519.Verify(json, sig[..63], pub));
        Assert.False(Ed25519.Verify(json, sig, pub[..31]));
        Assert.False(Ed25519.Verify(json, WindowsUpdate626Vectors.M2KeySig, pub));
    }

    // MARK: Manifest

    [Fact]
    public void AManifestSignedByACompiledInKeyIsRead()
    {
        // Mutant: not checking the signature over the exact bytes before reading them.
        var manifest = UpdateManifest.Read(WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig,
            Production(), Now);
        Assert.Equal("windows", manifest.Platform);
        Assert.Equal("m1", manifest.KeyId);
        Assert.Equal("0.2.5", manifest.Version);
        Assert.Equal(5, manifest.Build);
        Assert.Equal(123456, manifest.Size);
        Assert.Equal("https://osratech.com/windows/OSRA-Kids-0.2.5-win-x64-signed.msi", manifest.Url);
        Assert.False(manifest.Urgent);
    }

    [Fact]
    public void ATamperedManifestIsRefused()
    {
        // Mutant: reading the JSON before or without the signature check. One digit changed, same signature.
        var tampered = Encoding.UTF8.GetBytes(Encoding.UTF8.GetString(WindowsUpdate626Vectors.ValidJson).Replace("123456", "123457"));
        var problem = Assert.Throws<UpdateProblemException>(() =>
            UpdateManifest.Read(tampered, WindowsUpdate626Vectors.ValidSig, Production(), Now));
        Assert.Equal(UpdateProblem.BadSignature, problem.Problem);
    }

    [Fact]
    public void TheSecondCompiledInKeyWorksAndAnUnknownKeyIsRefused()
    {
        // Mutant: only the first key usable (rotation impossible), or any key accepted.
        var viaM2 = UpdateManifest.Read(WindowsUpdate626Vectors.M2KeyJson, WindowsUpdate626Vectors.M2KeySig, Production(), Now);
        Assert.Equal("m2", viaM2.KeyId);
        Assert.Equal(7, viaM2.Build);

        var onlyM1 = Production() with { Keys = new Dictionary<string, string> { ["m1"] = WindowsUpdate626Vectors.M1 } };
        var problem = Assert.Throws<UpdateProblemException>(() =>
            UpdateManifest.Read(WindowsUpdate626Vectors.M2KeyJson, WindowsUpdate626Vectors.M2KeySig, onlyM1, Now));
        Assert.Equal(UpdateProblem.BadSignature, problem.Problem);

        var wrongId = Assert.Throws<UpdateProblemException>(() =>
            UpdateManifest.Read(WindowsUpdate626Vectors.KeyIdMismatchJson, WindowsUpdate626Vectors.KeyIdMismatchSig, Production(), Now));
        Assert.Equal(UpdateProblem.BadSignature, wrongId.Problem);
    }

    [Fact]
    public void AnotherPlatformAnExpiredManifestAndABadAddressAreRefused()
    {
        // Mutant: a Mac manifest or a manifest for another host accepted on Windows, or the expiry ignored.
        var cases = new (byte[] Json, byte[] Sig, UpdateProblem Expected)[]
        {
            (WindowsUpdate626Vectors.WrongPlatformJson, WindowsUpdate626Vectors.WrongPlatformSig, UpdateProblem.WrongPlatform),
            (WindowsUpdate626Vectors.ExpiredJson, WindowsUpdate626Vectors.ExpiredSig, UpdateProblem.ExpiredManifest),
            (WindowsUpdate626Vectors.BadUrlJson, WindowsUpdate626Vectors.BadUrlSig, UpdateProblem.BadUrl),
            (WindowsUpdate626Vectors.BadUrlDotDotJson, WindowsUpdate626Vectors.BadUrlDotDotSig, UpdateProblem.BadUrl),
            (WindowsUpdate626Vectors.VersionBuildMismatchJson, WindowsUpdate626Vectors.VersionBuildMismatchSig, UpdateProblem.BadManifest),
            (WindowsUpdate626Vectors.BuildTooBigJson, WindowsUpdate626Vectors.BuildTooBigSig, UpdateProblem.BadManifest),
        };
        foreach (var (json, sig, expected) in cases)
        {
            var problem = Assert.Throws<UpdateProblemException>(() => UpdateManifest.Read(json, sig, Production(), Now));
            Assert.Equal(expected, problem.Problem);
        }

        // A staging build refuses the live folder, and the live build refuses the staging folder.
        var staging = new UpdateChannel(new Dictionary<string, string> { ["m1"] = WindowsUpdate626Vectors.M1 },
            "/windows/staging/", "stable", [SignerA]);
        Assert.Throws<UpdateProblemException>(() =>
            UpdateManifest.Read(WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig, staging, Now));
        Assert.Equal(5, UpdateManifest.Read(WindowsUpdate626Vectors.StagingJson, WindowsUpdate626Vectors.StagingSig, staging, Now).Build);
        Assert.Throws<UpdateProblemException>(() =>
            UpdateManifest.Read(WindowsUpdate626Vectors.StagingJson, WindowsUpdate626Vectors.StagingSig, Production(), Now));
    }

    [Theory]
    [InlineData("https://osratech.com/windows/OSRA-Kids-0.2.5-win-x64-signed.msi", true)]
    [InlineData("https://osratech.com/windows/OSRA.Kids_release-1.msi", true)]
    [InlineData("http://osratech.com/windows/OSRA-Kids.msi", false)]
    [InlineData("https://osratech.com.evil.example/windows/OSRA-Kids.msi", false)]
    [InlineData("https://osratech.com/windows/../windows/OSRA-Kids.msi", false)]
    [InlineData("https://osratech.com/windows/%2e%2e/OSRA-Kids.msi", false)]
    [InlineData("https://osratech.com/windows/OSRA-Kids.msi?x=1", false)]
    [InlineData("https://osratech.com/windows/.hidden.msi", false)]
    [InlineData("https://osratech.com/windows/OSRA-Kids.exe", false)]
    [InlineData("https://osratech.com/windows/sub/OSRA-Kids.msi", false)]
    public void TheAddressCheckIsPartByPart(string address, bool accepted)
    {
        // Mutant: a prefix check that lets a foreign host, a query or a way up through.
        Assert.Equal(accepted, Production().AcceptsPackage(address));
    }

    [Fact]
    public void TheBuiltInChannelIsOffUntilKeysAndSignersAreCompiledIn()
    {
        // Mutant: updating from a build that knows no key or no signer.
        Assert.False(UpdateChannel.BuiltIn.IsOn);
        Assert.Empty(UpdateChannel.BuiltIn.Keys);
        Assert.Empty(UpdateChannel.BuiltIn.SignerThumbprints);
#if DEBUG
        Assert.Equal("/windows/staging/", UpdateChannel.BuiltIn.Folder);
        Assert.Equal("stable", UpdateChannel.BuiltIn.Name);
#else
        Assert.Equal("/windows/", UpdateChannel.BuiltIn.Folder);
        Assert.Equal("production", UpdateChannel.BuiltIn.Name);
#endif
        Assert.Equal("https://osratech.com/windows/latest.json", new Uri($"https://{UpdateChannel.Host}/windows/latest.json").ToString());
    }

    // MARK: Freeze memory

    [Fact]
    public void AnOlderOrReplayedManifestIsRefused()
    {
        // Mutant: a signed older manifest allowed after a newer one was taken (downgrade or replay).
        var memory = new UpdateMemory();
        var first = Manifest(build: 5, version: "0.2.5", releasedAt: "2026-12-25T00:00:00Z");
        memory.Take(first, Now);
        Assert.Equal(5, memory.NewestBuild);

        var older = Manifest(build: 4, version: "0.2.4", releasedAt: "2026-12-25T01:00:00Z");
        Assert.Equal(UpdateProblem.StaleManifest,
            Assert.Throws<UpdateProblemException>(() => memory.Take(older, Now.AddHours(1))).Problem);

        var replayed = Manifest(build: 5, version: "0.2.5", releasedAt: "2026-12-24T00:00:00Z");
        Assert.Equal(UpdateProblem.StaleManifest,
            Assert.Throws<UpdateProblemException>(() => memory.Take(replayed, Now.AddHours(1))).Problem);

        var newerSameBuild = Manifest(build: 5, version: "0.2.5", releasedAt: "2026-12-25T06:00:00Z");
        memory.Take(newerSameBuild, Now.AddHours(2));
        Assert.Equal(6, memory.Tries + 6);
    }

    // MARK: Updater flow

    [Fact]
    public async Task AnUpdaterWithoutKeyAsksNobodyAndReportsNothing()
    {
        // Mutant: asking osratech.com or writing state from a build with no compiled-in key.
        var world = new World { Channel = new UpdateChannel(new Dictionary<string, string>(), "/windows/", "production", [SignerA]) };
        var updater = world.Build();
        await updater.LookAsync();
        Assert.Equal(0, world.Fetches);
        Assert.Equal(0, world.Downloads);
        Assert.Null(updater.Report());
        Assert.Contains("event=updates_off", world.Log);
    }

    [Fact]
    public async Task ANewerSignedManifestIsDownloadedCheckedAndInstalledOnce()
    {
        // Mutant: installing without the signature, the hash check or the signer check, or not reporting `installed`.
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();

        Assert.Equal(1, world.Fetches);
        Assert.Equal(1, world.Downloads);
        Assert.Equal(2, world.Inspects); // once after download, once right before msiexec
        Assert.Equal(1, world.Installs);
        Assert.StartsWith("OSRA-Kids-", Path.GetFileName(world.Installed.Single()));
        Assert.EndsWith(".msi", world.Installed.Single());
        Assert.Equal(5, world.Store.Memory.NewestBuild);
        Assert.Equal(5, world.Store.Memory.InstallingNow!.Build);
        Assert.Equal("downloaded", updater.Report()!.Result);
        Assert.Contains("event=update_downloaded build=5", world.Log);
        Assert.Contains("event=update_installing build=5", world.Log);

        // The service restarts as the new build: it learns it runs and clears the installing mark.
        var restarted = world.Build(runningBuild: 5);
        restarted.Started();
        Assert.Equal("installed", restarted.Report()!.Result);
        Assert.Equal(5, restarted.Report()!.Build);
        Assert.Null(world.Store.Memory.InstallingNow);
        Assert.Contains("event=updated build=5", world.Log);
        Assert.DoesNotContain("signed.msi", string.Join("\n", world.Log));
    }

    [Fact]
    public async Task AnEqualOrOlderBuildIsNotDownloaded()
    {
        // Mutant: reinstalling the same build, or updating because the manifest is signed.
        var world = new World { RunningBuild = 5, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.Equal(1, world.Fetches);
        Assert.Equal(0, world.Downloads);
        Assert.Equal(0, world.Installs);
        Assert.Equal("up_to_date", updater.Report()!.Result);
    }

    [Fact]
    public async Task AManifestOlderThanTheNewestRememberedIsRefused()
    {
        // Mutant: the freeze memory not consulted, so an older signed manifest is taken after a newer one.
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.Store.Memory.NewestBuild = 9;
        world.Store.Memory.NewestRelease = new DateTimeOffset(2027, 1, 1, 0, 0, 0, TimeSpan.Zero);
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.Equal(0, world.Downloads);
        Assert.Contains("event=update_refused reason=stale_manifest", world.Log);
        Assert.Equal("failed", updater.Report()!.Result);
        Assert.Equal("stale_manifest", updater.Report()!.Problem!.Value.Code());
    }

    [Theory]
    [InlineData("expired", "expired_manifest")]
    [InlineData("wrongPlatform", "wrong_platform")]
    [InlineData("badUrl", "bad_url")]
    [InlineData("keyIdMismatch", "bad_signature")]
    [InlineData("versionBuildMismatch", "bad_manifest")]
    [InlineData("tampered", "bad_signature")]
    public async Task ARefusedManifestIsNeverDownloaded(string vector, string expectedCode)
    {
        // Mutant: one check dropped from the read path, or the manifest used before the refusal is recorded.
        var json = vector switch
        {
            "expired" => WindowsUpdate626Vectors.ExpiredJson,
            "wrongPlatform" => WindowsUpdate626Vectors.WrongPlatformJson,
            "badUrl" => WindowsUpdate626Vectors.BadUrlJson,
            "keyIdMismatch" => WindowsUpdate626Vectors.KeyIdMismatchJson,
            "versionBuildMismatch" => WindowsUpdate626Vectors.VersionBuildMismatchJson,
            _ => Encoding.UTF8.GetBytes(Encoding.UTF8.GetString(WindowsUpdate626Vectors.ValidJson).Replace("123456", "123457")),
        };
        var sig = vector switch
        {
            "expired" => WindowsUpdate626Vectors.ExpiredSig,
            "wrongPlatform" => WindowsUpdate626Vectors.WrongPlatformSig,
            "badUrl" => WindowsUpdate626Vectors.BadUrlSig,
            "keyIdMismatch" => WindowsUpdate626Vectors.KeyIdMismatchSig,
            "versionBuildMismatch" => WindowsUpdate626Vectors.VersionBuildMismatchSig,
            _ => WindowsUpdate626Vectors.ValidSig,
        };
        var world = new World { RunningBuild = 4, Answer = (json, sig) };
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.Equal(0, world.Downloads);
        Assert.Equal(0, world.Installs);
        Assert.Contains($"event=update_refused reason={expectedCode}", world.Log);
        Assert.Equal("failed", updater.Report()!.Result);
        Assert.Equal(expectedCode, updater.Report()!.Problem!.Value.Code());
    }

    [Fact]
    public async Task ABadConnectionUsesNoTryButABadPackageDoes()
    {
        // Mutant: a network error counted against the package, or a bad hash retried at once for ever.
        var network = new World
        {
            RunningBuild = 4,
            Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
            DownloadProblem = UpdateProblem.Download,
        };
        var updater = network.Build();
        network.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.Equal(1, network.Downloads);
        Assert.Equal(0, network.Store.Memory.Tries);
        Assert.Equal("download", updater.Report()!.Problem!.Value.Code());
        network.Now += TimeSpan.FromMinutes(5);
        await updater.LookAsync();
        Assert.Equal(1, network.Downloads); // waits an hour before asking for the file again
        network.Now += TimeSpan.FromHours(1);
        await updater.LookAsync();
        Assert.Equal(2, network.Downloads);

        var badHash = new World
        {
            RunningBuild = 4,
            Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
            InspectProblem = UpdateProblem.BadHash,
        };
        var second = badHash.Build();
        badHash.Now += TimeSpan.FromMinutes(11);
        await second.LookAsync();
        Assert.Equal(0, badHash.Installs);
        Assert.Equal(1, badHash.Store.Memory.Tries);
        Assert.Equal("bad_hash", second.Report()!.Problem!.Value.Code());
        Assert.False(badHash.Store.Packages.ContainsKey("abababababababababababababababababababababababababababababababab"));
    }

    [Fact]
    public async Task AnInstallThatFailsReportsItAndDeletesThePackage()
    {
        // Mutant: a failed msiexec called "downloaded", or the refused package kept for the next try.
        var world = new World
        {
            RunningBuild = 4,
            Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
            InstallResult = false,
        };
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.Equal(1, world.Installs);
        Assert.Null(world.Store.Memory.InstallingNow);
        Assert.Equal("installer_failed", updater.Report()!.Problem!.Value.Code());
        Assert.Equal(1, world.Store.Memory.Tries);
        Assert.Empty(world.Store.Packages);
        Assert.Contains("event=update_failed reason=installer_failed", world.Log);
    }

    [Fact]
    public async Task AfterThreeFailedInstallsItWaitsForTheNextManifest()
    {
        // Mutant: retrying a failing installer for ever, or retrying it several times a day.
        var world = new World
        {
            RunningBuild = 4,
            Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
            InstallResult = false,
        };
        var updater = world.Build();
        for (var day = 0; day < 4; day++)
        {
            world.Now += day == 0 ? TimeSpan.FromMinutes(11) : TimeSpan.FromDays(1);
            await updater.LookAsync();
        }
        Assert.Equal(3, world.Installs);
        Assert.Equal(3, world.Store.Memory.Tries);
        Assert.False(UpdatePolicy.MayTry(world.Store.Memory, world.Now));
    }

    [Fact]
    public async Task AnInstallThatNeverReportsBackIsInterrupted()
    {
        // Mutant: the installing mark never expiring (update stuck for ever), or marked failed at once.
        var sha = "abababababababababababababababababababababababababababababababab";
        var world = new World { RunningBuild = 4 };
        world.Store.Memory.NewestBuild = 5;
        world.Store.Packages[sha] = 123456;
        world.Store.Memory.InstallingNow = new UpdateMemory.Installing { Build = 5, Sha256 = sha, StartedAt = Now.AddMinutes(-30) };
        var updater = world.Build();
        await updater.LookAsync();
        Assert.Null(world.Store.Memory.InstallingNow);
        Assert.Empty(world.Store.Packages);
        Assert.Equal("interrupted", updater.Report()!.Problem!.Value.Code());
        Assert.Equal(0, world.Installs);

        // Inside the 20-minute window it is still installing: nothing is touched.
        var live = new World { RunningBuild = 4 };
        live.Store.Memory.NewestBuild = 5;
        live.Store.Memory.InstallingNow = new UpdateMemory.Installing { Build = 5, Sha256 = sha, StartedAt = Now.AddMinutes(-5) };
        var still = live.Build();
        await still.LookAsync();
        Assert.NotNull(live.Store.Memory.InstallingNow);
        Assert.Equal(0, live.Installs);
    }

    [Fact]
    public async Task TheFileIsCheckedAgainRightBeforeInstalling()
    {
        // Mutant: the checks done once at download and the file trusted minutes later (TOCTOU).
        var world = new World
        {
            RunningBuild = 4,
            Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
            InspectAnswers = new Queue<UpdateProblem?>(new UpdateProblem?[] { null, UpdateProblem.BadHash }),
        };
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.Equal(2, world.Inspects);
        Assert.Equal(0, world.Installs);
        Assert.Equal("bad_hash", updater.Report()!.Problem!.Value.Code());
        Assert.Empty(world.Store.Packages);
    }

    [Fact]
    public async Task ALostSaveDoesNotInstallOrAcceptTheManifest()
    {
        // Mutant: installing after the installing mark could not be written, or using a manifest the memory refused.
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.Store.SaveResult = false;
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.Equal(0, world.Downloads);
        Assert.Equal(0, world.Installs);
        Assert.Equal(0, updater.Report()?.Build ?? 0);
    }

    // MARK: Report shape and the capability block

    [Fact]
    public void AnUpdateReportHoldsTheServersFieldsAndNoPath()
    {
        // Mutant: a field name the server's SelfUpdateSchema refuses, or a path or host in the report.
        var report = UpdateReport.Failed(Now, UpdateProblem.BadHash, 5);
        var json = report.Json("production");
        Assert.Equal("production", json["channel"]);
        Assert.Equal("failed", json["lastResult"]);
        Assert.Equal("bad_hash", json["failureCode"]);
        Assert.Equal(5, json["build"]);
        Assert.Equal("2026-12-25T10:00:00.000Z", json["lastCheckAt"]);
        var text = JsonSerializer.Serialize(json);
        Assert.DoesNotContain("msi", text);
        Assert.DoesNotContain("osratech", text);
        var ok = UpdateReport.UpToDate(Now).Json("production");
        Assert.False(ok.ContainsKey("failureCode"));
        Assert.False(ok.ContainsKey("build"));
    }

    [Fact]
    public async Task TheUpdateBlockRidesTheNormalReportBesideTheTrayCapabilities()
    {
        // Mutant: the update block lost, or replacing the tray's capabilities instead of adding to them.
        var dir = Path.Combine(Path.GetTempPath(), "osra-update-block-tests", Guid.NewGuid().ToString("N"));
        var store = new LocalRuleStore(NullLogger<LocalRuleStore>.Instance, Path.Combine(dir, "agent.db"), Path.Combine(dir, "status.json"));
        var capabilities = new DesktopCapabilitiesStore();
        capabilities.Update(DesktopCapabilities.Create(new TestAccountIdentity(false),
            new RuntimeFacts(HasParentPin: true, TrayConnected: true, ProcessBlocking: true, WebFiltering: true)));
        var api = new TelemetryApi();
        var reporter = new UpdateReporter { Current = UpdateReport.Failed(Now, UpdateProblem.BadHash, 5), ChannelName = "production" };
        var uploader = new TelemetryUploader(NullLogger<TelemetryUploader>.Instance, store, api,
            new AgentConfig { DeviceId = "device-1" }, capabilities, updates: reporter);
        try
        {
            await uploader.UploadOnce(CancellationToken.None);
            var block = api.Batch!.Capabilities!.Value.GetProperty("update");
            Assert.Equal("production", block.GetProperty("channel").GetString());
            Assert.Equal("failed", block.GetProperty("lastResult").GetString());
            Assert.Equal("bad_hash", block.GetProperty("failureCode").GetString());
            Assert.Equal(5, block.GetProperty("build").GetInt32());
            Assert.Equal("ready", api.Batch.Capabilities.Value.GetProperty("features").GetProperty("child_account_admin").GetString());
            Assert.Equal("tray", api.Batch.Capabilities.Value.GetProperty("source").GetString());

            reporter.Current = null;
            await uploader.UploadOnce(CancellationToken.None);
            Assert.False(api.Batch.Capabilities!.Value.TryGetProperty("update", out _));
        }
        finally
        {
            store.Dispose();
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    // MARK: The protected store

    [Fact]
    public void TheFileStoreRoundTripsMemoryAndThePackageBesideIt()
    {
        var dir = Path.Combine(Path.GetTempPath(), "osra-update-store-" + Guid.NewGuid().ToString("N"));
        var store = new FileUpdateStore(dir, replace: null, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
        try
        {
            var memory = new UpdateMemory { NewestBuild = 5, NewestRelease = Now, Tries = 1 };
            Assert.True(store.Save(memory), store.LastError?.ToString());
            var loaded = store.Load();
            Assert.Equal(5, loaded.NewestBuild);
            Assert.Equal(Now, loaded.NewestRelease);
            Assert.Equal(1, loaded.Tries);

            var sha = new string('a', 64);
            var path = store.PackagePath(sha);
            Assert.EndsWith(".msi", path);
            Assert.False(store.PackageExists(sha, 10));
            File.WriteAllBytes(path, new byte[10]);
            Assert.True(store.PackageExists(sha, 10));
            Assert.False(store.PackageExists(sha, 11));
            store.DeletePackage(sha);
            Assert.False(File.Exists(path));

            Assert.Throws<ArgumentException>(() => store.PackagePath("../evil"));
            Assert.Throws<ArgumentException>(() => store.PackagePath(new string('z', 64)));
            Assert.True(store.Save(new UpdateMemory()), store.LastError?.ToString());
            Assert.Equal(0, store.Load().NewestBuild);
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    [Fact]
    public void TheFileStoreProtectsItsDirectoryToSystemAndAdministrators()
    {
        // Mutant: a standard account able to replace the downloaded MSI or the freeze memory.
        var dir = Path.Combine(Path.GetTempPath(), "osra-update-protect-" + Guid.NewGuid().ToString("N"));
        System.IO.Directory.CreateDirectory(dir);
        var store = new FileUpdateStore(dir, directoryIsTrusted: _ => true);
        var empty = store.Load();
        Assert.Equal(0, empty.NewestBuild);
        Assert.Equal(0, empty.Tries);
        var security = new DirectoryInfo(dir).GetAccessControl();
        Assert.True(security.AreAccessRulesProtected);
        var rules = security.GetAccessRules(true, false, typeof(System.Security.Principal.SecurityIdentifier))
            .Cast<System.Security.AccessControl.FileSystemAccessRule>().ToArray();
        Assert.Equal(2, rules.Length);
        Assert.Contains(rules, rule => rule.IdentityReference.Value == "S-1-5-18" && rule.FileSystemRights == System.Security.AccessControl.FileSystemRights.FullControl);
        Assert.Contains(rules, rule => rule.IdentityReference.Value == "S-1-5-32-544" && rule.FileSystemRights == System.Security.AccessControl.FileSystemRights.FullControl);
    }

    // #626 follow-up 4 (Ahmed 8089783458 point 4): FileUpdateStore.LastError is what the updater reads as Unusable:
    // an untrusted folder or a failed save makes it true; a save that works clears it. A damaged state file is not the
    // folder's fault: a fresh memory, the store stays usable, the next save replaces it.
    [Fact]
    public void TheFileStoreIsUnusableWhileItsFolderIsNotTrustedOrCannotBeWritten()
    {
        var dir = Path.Combine(Path.GetTempPath(), "osra-update-unusable-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            var untrusted = new FileUpdateStore(dir, directoryIsTrusted: _ => false, protect: _ => { });
            Assert.False(untrusted.Unusable);
            Assert.Equal(0, untrusted.Load().NewestBuild);
            Assert.NotNull(untrusted.LastError);
            Assert.True(untrusted.Unusable);
            Assert.False(untrusted.Save(new UpdateMemory()));

            var trusted = new FileUpdateStore(dir, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
            Assert.True(trusted.Save(new UpdateMemory { NewestBuild = 7 }), trusted.LastError?.ToString());
            Assert.False(trusted.Unusable);
            Assert.Null(trusted.LastError);
            Assert.Equal(7, trusted.Load().NewestBuild);
            Assert.False(trusted.Unusable);

            File.WriteAllText(Path.Combine(dir, "state.json"), "{ not json");
            Assert.Equal(0, trusted.Load().NewestBuild);
            Assert.False(trusted.Unusable);
            Assert.True(trusted.Save(new UpdateMemory { NewestBuild = 8 }));
            Assert.Equal(8, trusted.Load().NewestBuild);
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    // #626 follow-up 4 (Ahmed 8089783458 point 4): an update store that cannot be used (untrusted/unwritable folder) is
    // reported as a failed check with reason `storage`; no try is used, nothing is fetched, downloaded or installed, and
    // the next look asks again. Once the folder works again the updater goes on by itself.
    // Mutants: swallowing the store error (no report); counting a try; fetching or installing with a store that cannot save.
    [Fact]
    public async Task AnUnusableStoreIsReportedAsStorageFailureAndUsesNoTry()
    {
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.Store.Unusable = true;
        world.Store.SaveResult = false;
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();

        var report = updater.Report()!;
        Assert.Equal("failed", report.Result);
        Assert.Equal("storage", report.Problem!.Value.Code());
        Assert.Null(report.Build); // nothing was ever accepted: no build to name
        Assert.Equal("storage", report.Json("production")["failureCode"]);
        Assert.Equal(0, world.Fetches);
        Assert.Equal(0, world.Downloads);
        Assert.Equal(0, world.Installs);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_failed reason=storage"));

        world.Now += TimeSpan.FromMinutes(1); // still unusable: still reported, one log line, no try, nothing fetched
        await updater.LookAsync();
        Assert.Equal("storage", updater.Report()!.Problem!.Value.Code());
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_failed reason=storage"));
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Equal(0, world.Fetches);

        world.Store.SaveResult = true; // the folder works again: the next look saves, fetches, downloads and installs
        world.Now += TimeSpan.FromMinutes(1);
        await updater.LookAsync();
        Assert.False(world.Store.Unusable);
        Assert.Equal(1, world.Fetches);
        Assert.Equal(1, world.Downloads);
        Assert.Equal(1, world.Installs);
        Assert.Equal(0, world.Store.Memory.Tries);
    }

    // #626 follow-up 4 (lead 8092406238): a state file that cannot be read for a moment must not be overwritten with an
    // empty memory. Load() runs once in the constructor; if another program holds the file, the memory starts empty and
    // the store is unusable. The updater then reads again first; only a read that works — the file read, gone or
    // damaged — is followed by a save. Meanwhile: storage, no try, nothing fetched or started. When the file is free
    // again the old memory is back on its own: the two tries, the newest build and the waiting restart.
    // Mutants: saving the empty memory over the good one after a failed read; not reading again; starting an install
    // from the restored waiting memory.
    [Fact]
    public async Task AStateFileThatCouldNotBeReadIsNotOverwrittenAndItsWaitingRestartAndTriesComeBack()
    {
        var dir = Path.Combine(Path.GetTempPath(), "osra-update-read-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var store = new FileUpdateStore(dir, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
        var statePath = Path.Combine(dir, "state.json");
        try
        {
            var good = new UpdateMemory
            {
                NewestBuild = 5,
                NewestRelease = new DateTimeOffset(2026, 12, 25, 0, 0, 0, TimeSpan.Zero),
                FirstSeen = Now - TimeSpan.FromDays(2),
                Tries = 2,
                LastTry = Now - TimeSpan.FromDays(1),
                RebootPending = new UpdateMemory.RebootWaiting { Build = 5, Sha256 = new string('a', 64) },
            };
            Assert.True(store.Save(good), store.LastError?.ToString());

            // Another program holds the state file: the read in the constructor fails and the memory starts empty.
            var world = new World
            {
                RunningBuild = 4,
                StoreOverride = store,
                Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
            };
            var updater = (WindowsUpdater?)null;
            using (new FileStream(statePath, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            {
                updater = world.Build();
                Assert.True(store.LoadFailed);
                world.Now += TimeSpan.FromMinutes(11);
                await updater.LookAsync(); // reads again first: still held -> storage, nothing fetched or started
                Assert.Equal("storage", updater.Report()!.Problem!.Value.Code());
                Assert.Equal(0, world.Fetches);
                Assert.Equal(0, world.Downloads);
                Assert.Equal(0, world.Installs);
                Assert.Equal(1, world.Log.Count(entry => entry == "event=update_failed reason=storage"));
            }

            // The file was never overwritten: the good memory is still on disk (read with a separate reader, so the
            // updater's own store keeps its unusable state until its next look).
            var disk = new FileUpdateStore(dir, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
            var onDisk = disk.Load();
            Assert.Equal(5, onDisk.NewestBuild);
            Assert.Equal(2, onDisk.Tries);
            Assert.Equal(5, onDisk.RebootPending!.Build);

            // The next look reads again first: the memory is back — two tries and the waiting restart — and nothing is
            // started on top of the half-finished update. The server is asked as in every wait for a restart (#626
            // follow-up 3), and the report says what the computer waits for.
            world.Now += TimeSpan.FromMinutes(1);
            await updater!.LookAsync();
            Assert.Equal(1, world.Fetches);
            Assert.Equal("waiting_for_restart", updater.Report()!.Result);
            Assert.Equal(5, updater.Report()!.Build);
            Assert.Equal(0, world.Downloads);
            Assert.Equal(0, world.Installs);
            Assert.False(store.Unusable);
            var back = disk.Load();
            Assert.Equal(2, back.Tries);
            Assert.Equal(5, back.RebootPending!.Build);
            Assert.Equal(5, back.NewestBuild);
            Assert.DoesNotContain(world.Log, entry => entry.StartsWith("event=update_installing", StringComparison.Ordinal));
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    // #626 follow-up 4 (lead 8093369468/8093386148; Codex 8093348791): Started() runs once, right after the constructor.
    // If the state file could not be read then, Started() saw an empty memory and could not decide; its decision is
    // remembered and made exactly once when the memory comes back. This start was the restart: build 5 waits, build 5
    // runs and both programs beside it are build 5 -> installed, nothing waits any more; the newer manifest is taken
    // afterwards. Mutants: forgetting the start check (the parent never reads installed); deciding twice.
    [Fact]
    public async Task AfterARefusedReadAtTheStartTheStartCheckRunsOnceWhenTheMemoryIsBackAndReportsInstalled()
    {
        var dir = Path.Combine(Path.GetTempPath(), "osra-update-start-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var store = new FileUpdateStore(dir, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
        var statePath = Path.Combine(dir, "state.json");
        try
        {
            Assert.True(store.Save(new UpdateMemory
            {
                NewestBuild = 5,
                NewestRelease = new DateTimeOffset(2026, 12, 25, 0, 0, 0, TimeSpan.Zero),
                RebootPending = new UpdateMemory.RebootWaiting { Build = 5, Sha256 = new string('a', 64) },
            }), store.LastError?.ToString());
            var world = new World
            {
                RunningBuild = 5,
                TrayExeBuild = 5,
                ServiceExeBuild = 5,
                StoreOverride = store,
                Answer = (WindowsUpdate626Vectors.NewerJson, WindowsUpdate626Vectors.NewerSig),
            };
            WindowsUpdater updater;
            using (new FileStream(statePath, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            {
                updater = world.Build();
                updater.Started(); // the read failed: the decision is remembered, nothing is decided yet
                Assert.Null(updater.Report());
            }

            await updater.LookAsync(); // reads again first, makes the start decision once: installed
            Assert.Equal("installed", updater.Report()!.Result);
            Assert.Equal(5, updater.Report()!.Build);
            Assert.Equal(0, world.Fetches);
            Assert.Equal(0, world.Installs);
            Assert.Contains(world.Log, entry => entry == "event=updated build=5");
            var disk = new FileUpdateStore(dir, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
            var afterStart = disk.Load();
            Assert.Null(afterStart.RebootPending);
            Assert.Null(afterStart.InstallingNow);
            Assert.Equal(0, afterStart.Tries);

            // The regular look then takes the newer manifest and installs build 6.
            world.Now += TimeSpan.FromMinutes(11);
            await updater.LookAsync();
            Assert.Equal(1, world.Fetches);
            Assert.Equal(1, world.Downloads);
            Assert.Equal(1, world.Installs);
            Assert.Equal(6, disk.Load().NewestBuild);
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    // #626 follow-ups 3 and 4 together: the file was held when the service started again, but Windows did not. The start
    // check runs late and decides nothing, as at a start with a readable file: still waiting, nothing installed before
    // the real restart. Mutant: the late start check without the look at the Windows start.
    [Fact]
    public async Task AfterARefusedReadAServiceRestartWithoutAWindowsRestartStillWaitsAndInstallsNothing()
    {
        var dir = Path.Combine(Path.GetTempPath(), "osra-update-start-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var store = new FileUpdateStore(dir, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
        var statePath = Path.Combine(dir, "state.json");
        try
        {
            Assert.True(store.Save(new UpdateMemory
            {
                NewestBuild = 5,
                NewestRelease = new DateTimeOffset(2026, 12, 25, 0, 0, 0, TimeSpan.Zero),
                Tries = 1,
                RebootPending = new UpdateMemory.RebootWaiting { Build = 5, Sha256 = new string('a', 64), WindowsStart = "boot-1" },
            }), store.LastError?.ToString());
            var world = new World
            {
                RunningBuild = 4,
                TrayExeBuild = 4,
                ServiceExeBuild = 4,
                BootId = "boot-1",
                StoreOverride = store,
                Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
            };
            WindowsUpdater updater;
            using (new FileStream(statePath, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            {
                updater = world.Build();
                updater.Started();
            }

            for (var look = 0; look < 2; look++)
            {
                world.Now += TimeSpan.FromMinutes(11);
                await updater.LookAsync();
                Assert.Equal("waiting_for_restart", updater.Report()!.Result);
                Assert.Equal(5, updater.Report()!.Build);
            }
            Assert.Equal(1, world.Fetches);
            Assert.Equal(0, world.Downloads);
            Assert.Equal(0, world.Installs);
            var disk = new FileUpdateStore(dir, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
            var waiting = disk.Load();
            Assert.Equal(5, waiting.RebootPending!.Build);
            Assert.Equal(5, waiting.NewestBuild);
            Assert.Equal(1, waiting.Tries);
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    // #626 follow-up 4 (lead 8093386148; Codex 8093348791): the remembered start decision on a build that is still old
    // (build 4 runs, build 5 waits): exactly one failed try, as Started() decides today; a second look counts nothing more.
    [Fact]
    public async Task AfterARefusedReadAtTheStartAStillOldBuildCountsOneFailedTryAndNoSecondOne()
    {
        var dir = Path.Combine(Path.GetTempPath(), "osra-update-start-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var store = new FileUpdateStore(dir, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
        var statePath = Path.Combine(dir, "state.json");
        try
        {
            Assert.True(store.Save(new UpdateMemory
            {
                NewestBuild = 5,
                NewestRelease = new DateTimeOffset(2026, 12, 25, 0, 0, 0, TimeSpan.Zero),
                Tries = 1,
                RebootPending = new UpdateMemory.RebootWaiting { Build = 5, Sha256 = new string('a', 64) },
            }), store.LastError?.ToString());
            var world = new World
            {
                RunningBuild = 4,
                TrayExeBuild = 4,
                ServiceExeBuild = 4,
                StoreOverride = store,
                Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
            };
            WindowsUpdater updater;
            using (new FileStream(statePath, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            {
                updater = world.Build();
                updater.Started();
            }

            await updater.LookAsync();
            Assert.Equal("failed", updater.Report()!.Result);
            Assert.Equal(UpdateProblem.InstallerFailed, updater.Report()!.Problem);
            Assert.Equal(5, updater.Report()!.Build);
            var disk = new FileUpdateStore(dir, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
            var afterStart = disk.Load();
            Assert.Equal(2, afterStart.Tries); // one failed try more
            Assert.Null(afterStart.RebootPending);

            world.Now += TimeSpan.FromMinutes(1);
            await updater.LookAsync();
            Assert.Equal(2, disk.Load().Tries); // a second look counts nothing more
            Assert.Equal(0, world.Fetches);
            Assert.Equal(0, world.Installs);
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    // #626 follow-up 4 (lead 8093369468 row 3; Codex 8093348791): a refused read at the start with InstallingNow of the
    // build that runs now: the remembered start decision reports installed, not interrupted.
    [Fact]
    public async Task AfterARefusedReadAtTheStartTheInstallingBuildNowReportsInstalledNotInterrupted()
    {
        var dir = Path.Combine(Path.GetTempPath(), "osra-update-start-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        var store = new FileUpdateStore(dir, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
        var statePath = Path.Combine(dir, "state.json");
        try
        {
            Assert.True(store.Save(new UpdateMemory
            {
                NewestBuild = 5,
                NewestRelease = new DateTimeOffset(2026, 12, 25, 0, 0, 0, TimeSpan.Zero),
                InstallingNow = new UpdateMemory.Installing { Build = 5, Sha256 = new string('a', 64), StartedAt = Now },
            }), store.LastError?.ToString());
            var world = new World
            {
                RunningBuild = 5,
                TrayExeBuild = 5,
                ServiceExeBuild = 5,
                StoreOverride = store,
                Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
            };
            WindowsUpdater updater;
            using (new FileStream(statePath, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            {
                updater = world.Build();
                updater.Started();
            }

            await updater.LookAsync();
            Assert.Equal("installed", updater.Report()!.Result);
            Assert.Equal(5, updater.Report()!.Build);
            var disk = new FileUpdateStore(dir, directoryIsTrusted: _ => true, protect: _ => { }, fileSecurity: () => null);
            var afterStart = disk.Load();
            Assert.Null(afterStart.InstallingNow);
            Assert.Equal(0, afterStart.Tries);
            Assert.Contains(world.Log, entry => entry == "event=updated build=5");
            Assert.DoesNotContain(world.Log, entry => entry.Contains("interrupted", StringComparison.OrdinalIgnoreCase));
        }
        finally
        {
            try { Directory.Delete(dir, recursive: true); } catch (Exception) { }
        }
    }

    // MARK: #2287 / #624 — Windows too old, and closing the tray before an update

    [Fact]
    public async Task AWindowsBelowTheInstallersLimitHoldsTheUpdateWithItsOwnReasonAndUsesNoTry()
    {
        // #2287/#626 (lead 8072730505): too old is windows_too_old, asked again at every check, uses none of the three
        // tries, and the same unchanged manifest goes on by itself once Windows is up to date.
        // Mutants: counting it as installer_failed (one try a day, stops after three); not asking again while too old.
        var world = new World
        {
            RunningBuild = 4,
            Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
            TooOld = true,
        };
        var updater = world.Build();
        for (var i = 0; i < 4; i++)
        {
            world.Now += i == 0 ? TimeSpan.FromMinutes(11) : TimeSpan.FromMinutes(1);
            await updater.LookAsync();
        }
        Assert.Equal(0, world.Downloads);
        Assert.Equal(0, world.Installs);
        var memory = world.Store.Memory;
        Assert.Equal(0, memory.Tries);
        Assert.Equal(DateTimeOffset.MinValue, memory.LastTry);
        Assert.Equal("failed", memory.Last!.Result);
        Assert.Equal("windows_too_old", memory.Last.Problem!.Value.Code());
        Assert.True(UpdatePolicy.MayTry(memory, world.Now));
        Assert.Single(world.Log, entry => entry == "event=update_failed reason=windows_too_old");

        // Windows is updated: the same manifest, unchanged, is downloaded and installed without a new fetch.
        world.TooOld = false;
        var fetches = world.Fetches;
        world.Now += TimeSpan.FromMinutes(1);
        await updater.LookAsync();
        Assert.Equal(fetches, world.Fetches);
        Assert.Equal(1, world.Downloads);
        Assert.Equal(1, world.Installs);
        Assert.Single(world.Installed);
    }

    [Fact]
    public async Task AnotherInstallerErrorKeepsTheLimitOfThreeTries()
    {
        // #2287 point 3: only windows_too_old is free; any other failed install still stops after three tries.
        var world = new World
        {
            RunningBuild = 4,
            Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
            InstallResult = false,
        };
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        world.TooOld = true;
        world.Now += TimeSpan.FromDays(1);
        await updater.LookAsync();
        Assert.Equal(1, world.Store.Memory.Tries);
        world.TooOld = false;
        world.Now += TimeSpan.FromDays(1);
        await updater.LookAsync();
        world.Now += TimeSpan.FromDays(1);
        await updater.LookAsync();
        Assert.Equal(3, world.Installs);
        Assert.Equal(3, world.Store.Memory.Tries);
        Assert.False(UpdatePolicy.MayTry(world.Store.Memory, world.Now));
    }

    [Theory]
    [InlineData(22000, 1, true)]
    [InlineData(22631, 0, true)]
    [InlineData(21999, 6456, false)]
    [InlineData(19045, 6456, true)]
    [InlineData(19045, 10000, true)]
    [InlineData(19045, 6455, false)]
    [InlineData(19044, 6456, false)]
    [InlineData(19045, -1, false)]
    [InlineData(20348, 6456, false)]
    [InlineData(-1, -1, false)]
    public void WindowsSupportLimitsAreExactAtTheNumberAndOneBelow(int build, int update, bool supported)
    {
        // #2287/#626 point 3: both limits exactly at the number and one below; a missing number is below.
        Assert.Equal(supported, WindowsSupport.IsSupported(build, update));
    }

    [Fact]
    public void TheMinimumWindowsIsTheSameRuleAsTheInstallersOwnCondition()
    {
        // #2287/#626 point 1: the installer keeps its own check; a test compares it with the updater's constants.
        // Mutant: changing one side's numbers without the other.
        var wxs = File.ReadAllText(DesktopPath("installer", "OSRA.wxs"));
        var condition = System.Xml.Linq.XDocument.Parse(wxs).Descendants()
            .Single(element => element.Name.LocalName == "Launch").Attribute("Condition")!.Value;
        Assert.Contains($"OSRAWINDOWSBUILD >= {WindowsSupport.MinimumWindows11Build}", condition);
        Assert.Contains($"OSRAWINDOWSBUILD = {WindowsSupport.LastWindows10Build} AND OSRAWINDOWSUPDATE AND", condition);
        Assert.Contains($"\"#{WindowsSupport.MinimumWindows10Update}\"", condition);
        Assert.Equal(22000, WindowsSupport.MinimumWindows11Build);
        Assert.Equal(19045, WindowsSupport.LastWindows10Build);
        Assert.Equal(6456, WindowsSupport.MinimumWindows10Update);
    }

    [Fact]
    public async Task AnUpdateClosesTheTrayTheSameWayAsTheInstallerBeforeTheMsiRuns()
    {
        // #624/#626 (lead 8075260067): before an update the updater runs OSRA.Service.exe --close-tray, the one way the
        // installer (#2304) and a removal use, and builds no closing step of its own. Mutant: an own closing step, or
        // the MSI started before the tray is closed.
        var calls = new List<string>();
        var ok = await UpdateInstaller.InstallAsync(@"C:\ProgramData\OSRA\updates\pkg.msi",
            @"C:\Program Files\OSRA Kids\OSRA.Service.exe",
            exe => { calls.Add("close:" + exe); return Task.CompletedTask; },
            path => { calls.Add("msi:" + path); return Task.FromResult(InstallOutcome.Installed); });
        Assert.Equal(InstallOutcome.Installed, ok);
        Assert.Equal(new[]
        {
            @"close:C:\Program Files\OSRA Kids\OSRA.Service.exe",
            @"msi:C:\ProgramData\OSRA\updates\pkg.msi",
        }, calls);

        var start = UpdateInstaller.CloseTrayStartInfo(@"C:\Program Files\OSRA Kids\OSRA.Service.exe");
        Assert.Equal(@"C:\Program Files\OSRA Kids\OSRA.Service.exe", start.FileName);
        Assert.Equal("--close-tray", start.Arguments);
        Assert.Contains("--close-tray", File.ReadAllText(DesktopPath("installer", "OSRA.wxs")));
    }

    [Fact]
    public async Task ARebootRequiredUpdateWaitsForTheRestartAndDoesNotCountATry()
    {
        // #626 (lead 8086921417) and follow-up 3 (Ahmed 8089783458 point 3): msiexec 3010 is "waiting for a restart":
        // its own reported state `waiting_for_restart` with the waiting build (not `installed`, not `downloaded`), no
        // try used, one log line update_reboot_required, and nothing downloaded or installed again while it waits — the
        // server is still asked on its cadence.
        // Mutants: calling 3010 installed or downloaded; counting a try; downloading or installing before the restart;
        // not saying waiting_for_restart; stopping the asks while it waits.
        var world = new World
        {
            RunningBuild = 4,
            Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
        };
        world.InstallAnswers.Enqueue(InstallOutcome.RebootRequired);
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();

        Assert.Equal(1, world.Installs);
        Assert.Equal(0, world.Store.Memory.Tries);
        var waiting = world.Store.Memory.RebootPending!;
        Assert.Equal(5, waiting.Build);
        Assert.Equal("waiting_for_restart", updater.Report()!.Result);
        Assert.Equal(5, updater.Report()!.Build);
        Assert.Null(updater.Report()!.Problem);
        var json = updater.Report()!.Json("production");
        Assert.Equal("waiting_for_restart", json["lastResult"]);
        Assert.Equal(5, json["build"]);
        Assert.False(json.ContainsKey("failureCode"));
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_reboot_required build=5"));
        Assert.DoesNotContain(world.Log, entry => entry.StartsWith("event=updated", StringComparison.Ordinal));

        var fetches = world.Fetches;
        var downloads = world.Downloads;
        for (var i = 0; i < 3; i++)
        {
            world.Now += TimeSpan.FromDays(1);
            await updater.LookAsync();
        }
        Assert.True(world.Fetches > fetches, "the server is still asked while the update waits for the restart");
        Assert.Equal(downloads, world.Downloads);
        Assert.Equal(1, world.Installs);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.NotNull(world.Store.Memory.RebootPending);
        Assert.Equal("waiting_for_restart", updater.Report()!.Result); // the asks do not overwrite the waiting state
        Assert.Equal(5, updater.Report()!.Build);
    }

    [Fact]
    public void TheUrgentVectorIsAReadableManifestMarkedUrgent()
    {
        // #626 follow-up 3: the test-only urgent manifest (build 6) reads with Urgent true.
        var channel = new UpdateChannel(new Dictionary<string, string> { ["m2"] = WindowsUpdate626Vectors.UrgentKey },
            "/windows/", "production", [SignerA]);
        var manifest = UpdateManifest.Read(WindowsUpdate626Vectors.UrgentJson, WindowsUpdate626Vectors.UrgentSig, channel, Now);
        Assert.True(manifest.Urgent);
        Assert.Equal(6, manifest.Build);
    }

    [Fact]
    public async Task ANewerUrgentManifestWhileWaitingForTheRestartIsRememberedButNothingIsDownloadedOrInstalledBeforeIt()
    {
        // #626 follow-up 3 (Ahmed 8089783458 point 3): while msiexec 3010 waits for the restart the updater still asks
        // the server on the normal cadence, so a newer manifest — urgent or not — is seen and remembered in the freeze
        // memory; nothing is downloaded or installed before the restart, the report stays `waiting_for_restart` for the
        // build it waits on, and after the restart (installed) the normal look installs the newer build.
        // Mutants: not asking while waiting (the newer manifest is never seen); overwriting waiting_for_restart with
        // up_to_date or a failure; downloading or installing before the restart; forgetting the newer manifest.
        var world = new World
        {
            RunningBuild = 4,
            Channel = new UpdateChannel(new Dictionary<string, string>
            {
                ["m1"] = WindowsUpdate626Vectors.M1,
                ["m2"] = WindowsUpdate626Vectors.UrgentKey,
            }, "/windows/", "production", [SignerA]),
            Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
        };
        world.InstallAnswers.Enqueue(InstallOutcome.RebootRequired);
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync(); // build 5: downloaded, installed -> msiexec 3010
        Assert.Equal("waiting_for_restart", updater.Report()!.Result);
        Assert.Equal(5, updater.Report()!.Build);
        Assert.Equal(1, world.Installs);
        Assert.Equal(1, world.Downloads);

        // The publisher now offers a newer, urgent build 6; the next ask is six hours later.
        world.Answer = (WindowsUpdate626Vectors.UrgentJson, WindowsUpdate626Vectors.UrgentSig);
        world.Now += UpdatePolicy.AskEvery + TimeSpan.FromMinutes(1);
        await updater.LookAsync();

        Assert.Equal(2, world.Fetches);
        Assert.Equal(6, world.Store.Memory.NewestBuild); // remembered in the freeze memory
        Assert.Equal(1, world.Downloads);                // nothing downloaded before the restart
        Assert.Equal(1, world.Installs);                 // nothing installed before the restart
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.NotNull(world.Store.Memory.RebootPending);
        Assert.Equal("waiting_for_restart", updater.Report()!.Result); // the ask does not overwrite the waiting state
        Assert.Equal(5, updater.Report()!.Build);
        Assert.DoesNotContain(world.Log, entry => entry.StartsWith("event=updated", StringComparison.Ordinal));

        world.Now += TimeSpan.FromMinutes(1); // not due for another ask: nothing happens, the state holds
        await updater.LookAsync();
        Assert.Equal(2, world.Fetches);
        Assert.Equal(1, world.Installs);
        Assert.Equal("waiting_for_restart", updater.Report()!.Result);

        // The restart: build 5 is the running build and both programs beside it are build 5 -> installed.
        world.RunningBuild = 5;
        world.TrayExeBuild = 5;
        world.ServiceExeBuild = 5;
        world.BootId = "boot-2"; // Windows restarted
        var afterRestart = world.Build();
        afterRestart.Started();
        Assert.Equal("installed", afterRestart.Report()!.Result);
        Assert.Equal(5, afterRestart.Report()!.Build);

        // The normal look after the restart sees the remembered urgent manifest and installs build 6.
        world.Now += TimeSpan.FromMinutes(11);
        await afterRestart.LookAsync();
        Assert.Equal(3, world.Fetches);
        Assert.Equal(2, world.Downloads);
        Assert.Equal(2, world.Installs);
        Assert.Equal(6, world.Store.Memory.NewestBuild);
        Assert.Equal("downloaded", afterRestart.Report()!.Result);
        Assert.Equal(6, afterRestart.Report()!.Build);
        Assert.Equal(0, world.Store.Memory.Tries);
    }

    [Fact]
    public async Task AServiceRestartWithoutAWindowsRestartLeavesTheUpdateWaiting()
    {
        // #626 follow-up 3 (lead 8096863856 point 3): Started() also runs when only our service starts again, with no
        // restart of Windows. The Windows start id kept beside RebootPending tells the two apart: the same id means
        // nothing is decided and the update keeps waiting; a new id (Windows restarted) decides as usual.
        // Mutants: treating a service restart as a failed restart; ignoring the recorded id.
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.InstallAnswers.Enqueue(InstallOutcome.RebootRequired);
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.Equal(5, world.Store.Memory.RebootPending!.Build);
        Assert.Equal("boot-1", world.Store.Memory.RebootPending.WindowsStart);

        // Only the service starts again (a crash, a repair): same Windows start, build 4 still running.
        var again = world.Build();
        again.Started();
        Assert.NotNull(world.Store.Memory.RebootPending);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Equal("waiting_for_restart", again.Report()!.Result);
        Assert.Equal(5, again.Report()!.Build);
        Assert.DoesNotContain(world.Log, entry => entry.StartsWith("event=update_failed", StringComparison.Ordinal));

        // Then Windows really restarts: the running service and both programs are build 5 -> installed.
        world.RunningBuild = 5;
        world.TrayExeBuild = 5;
        world.ServiceExeBuild = 5;
        world.BootId = "boot-2";
        var afterRestart = world.Build();
        afterRestart.Started();
        Assert.Null(world.Store.Memory.RebootPending);
        Assert.Equal("installed", afterRestart.Report()!.Result);
        Assert.Equal(5, afterRestart.Report()!.Build);
        Assert.Equal(0, world.Store.Memory.Tries);
    }

    [Fact]
    public async Task AFailedRestartBlamesTheWaitingBuildAndUsesNoTryWhenANewerBuildIsRemembered()
    {
        // #626 follow-up 3 (lead 8096863856 point 1): while build 5 waits, build 6 (urgent) is remembered. If the
        // restart then finds build 5 not in place, the failure is for build 5 — not for 6, which was never tried — and
        // it uses neither a try nor the day of 6: the next look downloads build 6.
        // Mutants: reporting NewestBuild (6); counting a try; setting LastTry so 6 waits a day.
        var world = new World
        {
            RunningBuild = 4,
            Channel = new UpdateChannel(new Dictionary<string, string>
            {
                ["m1"] = WindowsUpdate626Vectors.M1,
                ["m2"] = WindowsUpdate626Vectors.UrgentKey,
            }, "/windows/", "production", [SignerA]),
            Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
        };
        world.InstallAnswers.Enqueue(InstallOutcome.RebootRequired);
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync(); // build 5 -> 3010

        world.Answer = (WindowsUpdate626Vectors.UrgentJson, WindowsUpdate626Vectors.UrgentSig);
        world.Now += UpdatePolicy.AskEvery + TimeSpan.FromMinutes(1);
        await updater.LookAsync(); // build 6 urgent remembered while build 5 waits
        Assert.Equal(6, world.Store.Memory.NewestBuild);
        Assert.Equal(5, world.Store.Memory.RebootPending!.Build);

        // Windows restarts, but the programs are still old (build 4): build 5 failed to take.
        world.BootId = "boot-2";
        var afterRestart = world.Build();
        afterRestart.Started();
        Assert.Null(world.Store.Memory.RebootPending);
        Assert.Equal("failed", afterRestart.Report()!.Result);
        Assert.Equal(5, afterRestart.Report()!.Build); // the waiting build, not 6
        Assert.Equal(UpdateProblem.InstallerFailed, afterRestart.Report()!.Problem);
        Assert.Equal(0, world.Store.Memory.Tries);                  // 5's failure uses no try ...
        Assert.Equal(DateTimeOffset.MinValue, world.Store.Memory.LastTry); // ... and not the day of 6

        // The next look installs build 6 at once.
        var installs = world.Installs;
        var downloads = world.Downloads;
        world.Now += TimeSpan.FromMinutes(11);
        await afterRestart.LookAsync();
        Assert.Equal(downloads + 1, world.Downloads);
        Assert.Equal(installs + 1, world.Installs);
        Assert.Equal("downloaded", afterRestart.Report()!.Result);
        Assert.Equal(6, afterRestart.Report()!.Build);
        Assert.Equal(0, world.Store.Memory.Tries);
    }

    [Fact]
    public async Task ADateSetBackWhileWaitingStillAsksWithinSixHours()
    {
        // #626 follow-up 3 (lead 8096863856 point 2): the waiting branch stands after Correct() and
        // `_nextQuestion = Min(_nextQuestion, now + AskEvery)`. With the date set back 30 days while it waits, the
        // six-hour question still comes within six hours of the new date.
        // Mutant: returning before those lines — no ask until the old date is reached.
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.InstallAnswers.Enqueue(InstallOutcome.RebootRequired);
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync(); // 3010 at 10:11; next question 16:11
        var fetches = world.Fetches;

        world.Now -= TimeSpan.FromDays(30); // the date is set back while it waits
        await updater.LookAsync();
        Assert.Equal(fetches, world.Fetches); // not due yet

        world.Now += TimeSpan.FromHours(5) + TimeSpan.FromMinutes(59);
        await updater.LookAsync();
        Assert.Equal(fetches, world.Fetches); // still inside the six hours

        world.Now += TimeSpan.FromMinutes(2); // six hours and one minute after the new date
        await updater.LookAsync();
        Assert.Equal(fetches + 1, world.Fetches); // the question came
        Assert.Equal("waiting_for_restart", updater.Report()!.Result);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Equal(1, world.Installs);
    }

    [Fact]
    public async Task AfterTheRestartWithBothProgramsNewTheUpdateIsInstalled()
    {
        // #626 (lead 8086921417): after the restart the service compares its own build with the installed OSRA.exe;
        // both new -> installed, no try used.
        var world = new World
        {
            RunningBuild = 4,
            Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
        };
        world.InstallAnswers.Enqueue(InstallOutcome.RebootRequired);
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();

        // The restart: the new service runs (build 5) and both installed programs beside it are build 5 too.
        world.RunningBuild = 5;
        world.TrayExeBuild = 5;
        world.ServiceExeBuild = 5;
        world.BootId = "boot-2"; // Windows restarted
        var afterRestart = world.Build();
        afterRestart.Started();

        var memory = world.Store.Memory;
        Assert.Null(memory.RebootPending);
        Assert.Null(memory.InstallingNow);
        Assert.Equal(0, memory.Tries);
        Assert.Equal("installed", afterRestart.Report()!.Result);
        Assert.Equal(5, afterRestart.Report()!.Build);
        Assert.Contains("event=updated build=5", world.Log);
    }

    [Theory]
    [InlineData(5, 4, 5)] // only OSRA.exe old
    [InlineData(5, 5, 4)] // only OSRA.Service.exe old
    [InlineData(5, 0, 5)] // OSRA.exe version unreadable
    [InlineData(5, 5, 0)] // OSRA.Service.exe version unreadable
    [InlineData(4, 5, 5)] // the running service came back old
    [InlineData(4, 4, 4)] // all three still old after the restart
    public async Task AfterTheRestartWithOneOldOrUnreadableProgramItIsAFailedTryWithItsReason(
        int serviceBuild, int trayExeBuild, int serviceExeBuild)
    {
        // #626 (leads 8086921417, 8087955081): after the restart the running service, OSRA.exe and OSRA.Service.exe
        // must all be the new build; anything else or an unreadable version -> a failed try with installer_failed,
        // the normal rule of three tries applies.
        var world = new World
        {
            RunningBuild = 4,
            Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig),
        };
        world.InstallAnswers.Enqueue(InstallOutcome.RebootRequired);
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();

        world.RunningBuild = serviceBuild;
        world.TrayExeBuild = trayExeBuild;
        world.ServiceExeBuild = serviceExeBuild;
        world.BootId = "boot-2"; // Windows restarted
        world.Now += TimeSpan.FromMinutes(2);
        var afterRestart = world.Build();
        afterRestart.Started();

        var memory = world.Store.Memory;
        Assert.Null(memory.RebootPending);
        Assert.Null(memory.InstallingNow);
        Assert.Equal(1, memory.Tries);
        Assert.Equal(world.Now, memory.LastTry);
        Assert.Equal("failed", afterRestart.Report()!.Result);
        Assert.Equal("installer_failed", afterRestart.Report()!.Problem!.Value.Code());
        Assert.Contains("event=update_failed reason=installer_failed", world.Log);
    }

    [Theory]
    [InlineData(0, InstallOutcome.Installed)]
    [InlineData(3010, InstallOutcome.RebootRequired)]
    [InlineData(1603, InstallOutcome.Failed)]
    [InlineData(1, InstallOutcome.Failed)]
    public void MsiexecExitCodesMapToInstalledWaitingForRestartOrFailed(int exitCode, InstallOutcome expected)
    {
        // #626: only 0 is installed; 3010 waits for the restart; anything else failed.
        Assert.Equal(expected, UpdateInstaller.OutcomeForExitCode(exitCode));
    }

    [Fact]
    public void TheInstalledProgramBuildsAreReadFromTheExeFileVersionsBesideTheService()
    {
        // #626 (lead 8087955081): the restart compares the builds of OSRA.exe and OSRA.Service.exe on disk, read from
        // their FileVersion (all three files carry Directory.Build.props' build). A missing file or folder is 0.
        var expected = System.Diagnostics.FileVersionInfo.GetVersionInfo(
            Path.Combine(AppContext.BaseDirectory, "OSRA.exe")).FileVersion!;
        var expectedService = System.Diagnostics.FileVersionInfo.GetVersionInfo(
            Path.Combine(AppContext.BaseDirectory, "OSRA.Service.exe")).FileVersion!;
        Assert.Equal(expected, expectedService);
        var revision = Version.Parse(expected).Revision;
        Assert.True(revision > 0);
        Assert.Equal((revision, revision), UpdateInstaller.InstalledProgramBuildsIn(AppContext.BaseDirectory));
        Assert.Equal((0, 0), UpdateInstaller.InstalledProgramBuildsIn(Path.Combine(AppContext.BaseDirectory, "no-such-folder")));
    }

    [Fact]
    public void TheThreeDesktopProjectsTakeTheirVersionFromOneSharedPlace()
    {
        // #626 (lead 8087955081): OSRA.dll, OSRA.Service.dll and OSRA.Agent.dll carry the build from
        // Directory.Build.props; the project files do not copy it by hand.
        var root = DesktopPath();
        var props = File.ReadAllText(Path.Combine(root, "Directory.Build.props"));
        Assert.Contains("<OsraVersionPrefix>0.1</OsraVersionPrefix>", props);
        Assert.Contains("<AssemblyVersion>$(OsraVersionPrefix).$(OsraBuild).$(OsraBuild)</AssemblyVersion>", props);
        Assert.Contains("<FileVersion>$(OsraVersionPrefix).$(OsraBuild).$(OsraBuild)</FileVersion>", props);
        foreach (var project in new[] { "FamilyShield.Agent.csproj", Path.Combine("src", "OSRA", "OSRA.csproj"),
                     Path.Combine("src", "OSRA.Service", "OSRA.Service.csproj") })
        {
            var text = File.ReadAllText(Path.Combine(root, project));
            Assert.DoesNotContain("<AssemblyVersion>", text);
            Assert.DoesNotContain("<FileVersion>", text);
        }
        var buildMsi = File.ReadAllText(Path.Combine(root, "installer", "Build-Msi.ps1"));
        Assert.Contains("The three published files do not carry the same build", buildMsi);
    }

    [Fact]
    public void TheSharedVersionMatchesTheVersionSchemeAndTheUpdatersManifestRule()
    {
        // #626 (lead 8087955081, scheme 8057393912; Codex 8088751810): with N = build, the shared files carry
        // major.minor.N.N (0.1.N.N) and the MSI's default ProductVersion is the first three fields (0.1.N). A manifest
        // for build N must say major.minor.N (UpdateManifest: three parts, third == build), so the MSI it points at
        // carries exactly the manifest's version — the same N in all three places. Mutant: the old 0.1.0.N files,
        // whose first three fields are 0.1.0 for every build and whose MSI 0.1.0 no manifest for build N accepts.
        var props = File.ReadAllText(Path.Combine(DesktopPath(), "Directory.Build.props"));
        var prefix = System.Text.RegularExpressions.Regex.Match(props, "<OsraVersionPrefix>([0-9]+\\.[0-9]+)</OsraVersionPrefix>").Groups[1].Value;
        Assert.Equal("0.1", prefix);
        foreach (var build in new[] { 1, 2, 7, 9999 })
        {
            var assemblyVersion = Version.Parse($"{prefix}.{build}.{build}");
            Assert.Equal(build, assemblyVersion.Revision);              // DesktopClientIdentity.Build
            var manifestVersion = $"{assemblyVersion.Major}.{assemblyVersion.Minor}.{assemblyVersion.Build}";
            Assert.Equal($"{prefix}.{build}", manifestVersion);          // major.minor.<build>
            var manifestParts = manifestVersion.Split('.');
            Assert.Equal(3, manifestParts.Length);
            Assert.Equal(build, int.Parse(manifestParts[2], System.Globalization.CultureInfo.InvariantCulture)); // UpdateManifest rule
            // Build-Msi.ps1's default -Version is the first three fields of the files' version (same string).
            var buildMsi = File.ReadAllText(Path.Combine(DesktopPath(), "installer", "Build-Msi.ps1"));
            Assert.Contains("$Version = \"$($agentVersion.Major).$($agentVersion.Minor).$($agentVersion.Build)\"", buildMsi);
        }
    }

    [Theory]
    [InlineData("ar-SA")]
    [InlineData("th-TH")]
    public void ReportAndManifestDatesStayInvariantUnderSaudiAndThaiCalendars(string cultureName)
    {
        // #626 (Ahmed 8089783458 point 1; Codex 8089872218): one exact UTC format, written and read with the invariant
        // culture. Mutants: DateTimeOffset.TryParse / ToString without the invariant culture -> ar-SA writes an
        // Islamic-calendar year and th-TH a Buddhist one; a manifest time without a zone is refused.
        var previous = CultureInfo.CurrentCulture;
        var previousUi = CultureInfo.CurrentUICulture;
        try
        {
            CultureInfo.CurrentCulture = new CultureInfo(cultureName);
            CultureInfo.CurrentUICulture = new CultureInfo(cultureName);

            // The instant is built from numeric UTC components, never parsed.
            var instant = new DateTimeOffset(2026, 12, 25, 10, 0, 0, TimeSpan.Zero);
            var json = UpdateReport.Failed(instant, UpdateProblem.BadHash, 5).Json("production");
            Assert.Equal("2026-12-25T10:00:00.000Z", json["lastCheckAt"]);
            Assert.Equal(UpdateReport.UpToDate(instant).Json("production")["lastCheckAt"], json["lastCheckAt"]);

            // Reading the signed manifest gives the exact instants, the expected values built independently of the parser.
            var manifest = UpdateManifest.Read(WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig,
                Production(), new DateTimeOffset(2026, 12, 25, 10, 0, 0, TimeSpan.Zero));
            Assert.Equal(new DateTimeOffset(2026, 12, 25, 0, 0, 0, TimeSpan.Zero), manifest.ReleasedAt);
            Assert.Equal(new DateTimeOffset(2027, 1, 24, 0, 0, 0, TimeSpan.Zero), manifest.ExpiresAt);

            // A time without its zone, or in another shape, is refused by the same reader the manifest uses.
            Assert.False(UpdateManifest.TryReadUtc("2026-12-25T00:00:00", out _));
            Assert.False(UpdateManifest.TryReadUtc("2026-12-25T00:00:00+00:00", out _));
            Assert.False(UpdateManifest.TryReadUtc("2026-12-25", out _));
            Assert.True(UpdateManifest.TryReadUtc("2026-12-25T00:00:00.000Z", out var read));
            Assert.Equal(new DateTimeOffset(2026, 12, 25, 0, 0, 0, TimeSpan.Zero), read);
        }
        finally
        {
            CultureInfo.CurrentCulture = previous;
            CultureInfo.CurrentUICulture = previousUi;
        }
    }

    private static string DesktopPath(params string[] parts)
    {
        var directory = Path.GetDirectoryName(SourceFile())!;
        return Path.Combine(Path.GetFullPath(Path.Combine(directory, "..", "..")), Path.Combine(parts));
    }

    private static string SourceFile([System.Runtime.CompilerServices.CallerFilePath] string path = "") => path;

    // MARK: Fakes

    private static UpdateManifest Manifest(int build, string version, string releasedAt) => new(
        1, "windows", "m1", version, build, $"https://osratech.com/windows/OSRA-Kids-{version}-win-x64-signed.msi",
        1000, new string('a', 64), false,
        DateTimeOffset.ParseExact(releasedAt, new[] { "yyyy-MM-dd'T'HH:mm:ss'Z'", "yyyy-MM-dd'T'HH:mm:ss.fff'Z'" },
            CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal),
        DateTimeOffset.ParseExact(releasedAt, new[] { "yyyy-MM-dd'T'HH:mm:ss'Z'", "yyyy-MM-dd'T'HH:mm:ss.fff'Z'" },
            CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal).AddDays(30));

    private sealed class World
    {
        public UpdateChannel Channel { get; init; } = Production();
        public int RunningBuild { get; set; }
        public FakeStore Store { get; init; } = new();

        /// <summary>#626 follow-up 4 (lead 8092406238): a real FileUpdateStore for the row that locks the state file; the World's download bookkeeping still uses <see cref="Store"/>.</summary>
        public IUpdateStore? StoreOverride { get; init; }
        public DateTimeOffset Now { get; set; } = WindowsUpdate626Tests.Now;
        public (byte[] Json, byte[] Signature)? Answer { get; set; }
        public UpdateProblem? DownloadProblem { get; init; }
        public UpdateProblem? InspectProblem { get; init; }
        public Queue<UpdateProblem?> InspectAnswers { get; init; } = new();
        public bool InstallResult { get; init; } = true;
        public int Fetches { get; private set; }
        public int Downloads { get; private set; }
        public int Inspects { get; private set; }
        public int Installs { get; private set; }
        public List<string> Log { get; } = [];
        public List<string> Installed { get; } = [];
        public bool TooOld { get; set; }
        public int TrayExeBuild { get; set; }
        public int ServiceExeBuild { get; set; }
        public Queue<InstallOutcome> InstallAnswers { get; } = new();

        /// <summary>#626 follow-up 3 (lead 8096863856 point 3): the id of this start of Windows; a Windows restart changes it.</summary>
        public string? BootId { get; set; } = "boot-1";

        public WindowsUpdater Build(int? runningBuild = null) => new(new UpdateEnvironment(
            Channel,
            runningBuild ?? RunningBuild,
            StoreOverride ?? Store,
            () => Now,
            _ =>
            {
                Fetches++;
                return Task.FromResult(Answer);
            },
            (manifest, path, _) =>
            {
                Downloads++;
                if (DownloadProblem is { } problem) return Task.FromResult<UpdateProblem?>(problem);
                Store.Packages[manifest.Sha256] = manifest.Size;
                return Task.FromResult<UpdateProblem?>(null);
            },
            (manifest, path, _) =>
            {
                Inspects++;
                if (InspectAnswers.Count > 0) return Task.FromResult(InspectAnswers.Dequeue());
                return Task.FromResult(InspectProblem);
            },
            (manifest, path, _) =>
            {
                Installs++;
                var outcome = InstallAnswers.Count > 0
                    ? InstallAnswers.Dequeue()
                    : InstallResult ? InstallOutcome.Installed : InstallOutcome.Failed;
                if (outcome == InstallOutcome.Installed) Installed.Add(path);
                return Task.FromResult(outcome);
            },
            Log.Add)
        {
            WindowsTooOld = () => TooOld,
            InstalledProgramBuilds = () => (TrayExeBuild, ServiceExeBuild),
            WindowsStarted = () => BootId,
        });
    }

    private sealed class FakeStore : IUpdateStore
    {
        public UpdateMemory Memory { get; set; } = new();
        public Dictionary<string, long> Packages { get; } = new();
        public bool SaveResult { get; set; } = true;

        /// <summary>#626 follow-up 4: the store cannot be used; a Save that works clears it, as FileUpdateStore.LastError.</summary>
        public bool Unusable { get; set; }

        /// <summary>#626 follow-up 4 (lead 8092406238): when set, Load cannot read the memory (an empty one comes back, store unusable).</summary>
        public bool LoadFailed { get; set; }

        public UpdateMemory Load()
        {
            if (!LoadFailed) return Memory.Clone();
            Unusable = true;
            return new UpdateMemory();
        }

        public bool Save(UpdateMemory memory)
        {
            if (!SaveResult)
            {
                Unusable = true;
                return false;
            }
            Memory = memory.Clone();
            Unusable = false;
            LoadFailed = false;
            return true;
        }

        public string PackagePath(string sha256) => "C:\\ProgramData\\OSRA\\updates\\OSRA-Kids-" + sha256 + ".msi";

        public bool PackageExists(string sha256, long size) => Packages.TryGetValue(sha256, out var stored) && stored == size;

        public void DeletePackage(string sha256) => Packages.Remove(sha256);
    }

    private sealed class UpdateReporter : IUpdateReporter
    {
        public UpdateReport? Current { get; set; }
        public UpdateReport? Report() => Current;
        public string ChannelName { get; init; } = "production";
    }

    private sealed class TelemetryApi : ApiClient
    {
        public TelemetryBatchDto? Batch { get; private set; }
        public TelemetryApi() : base(new HttpClient(), new AgentConfig()) { }
        internal override Task<bool> PostTelemetry(string deviceId, TelemetryBatchDto payload, CancellationToken ct = default)
        {
            Batch = payload;
            return Task.FromResult(true);
        }
        internal override Task<bool> PostActivityEvents(string deviceId, ActivityEventBatchDto batch, CancellationToken ct = default) =>
            Task.FromResult(true);
    }
}
