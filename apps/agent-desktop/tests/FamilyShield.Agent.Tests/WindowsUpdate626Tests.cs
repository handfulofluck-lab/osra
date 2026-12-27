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

        // The service restarts as the new build: it learns it runs and clears the installing mark. Both installed
        // programs beside it are the new build too (#626, lead 8094927024: installed only when all three are new).
        world.TrayExeBuild = 5;
        world.ServiceExeBuild = 5;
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

    // MARK: #2287 / #624 / #241 — Windows too old, the installer's own tray closing, and closed computers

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
    public async Task TheUpdaterClosesNoTrayOfItsOwnTheInstallerDoesItDuringTheUpgrade()
    {
        // #241 (lead 8091638012 point 4, superseding the updater's own closing of 8075260067): the updater closes no
        // tray of its own. installer/OSRA.wxs closes it in every removal — an upgrade removes the old version with
        // REMOVE="ALL" — after StopServices and the web-filter clean-up, so the tray and its page stay up until msiexec
        // stops the service. Mutants: the updater running --close-tray again; the MSI losing its CloseTray action, or
        // running it before the service is stopped.
        var calls = new List<string>();
        var ok = await UpdateInstaller.InstallAsync(@"C:\ProgramData\OSRA\updates\pkg.msi",
            path => { calls.Add("msi:" + path); return Task.FromResult(InstallOutcome.Installed); });
        Assert.Equal(InstallOutcome.Installed, ok);
        Assert.Equal(new[] { @"msi:C:\ProgramData\OSRA\updates\pkg.msi" }, calls);

        var installer = File.ReadAllText(DesktopPath("Services", "Update", "UpdateInstaller.cs"));
        Assert.DoesNotContain("--close-tray", installer);
        var wxs = File.ReadAllText(DesktopPath("installer", "OSRA.wxs"));
        Assert.Contains("--close-tray", wxs);
        Assert.Contains("Action=\"CloseTray\" After=\"WebFilterCleanup\" Condition=\"REMOVE=&quot;ALL&quot;\"", wxs);
        Assert.Contains("Action=\"WebFilterCleanup\" After=\"StopServices\"", wxs);
    }

    [Fact]
    public async Task ARebootRequiredUpdateWaitsForTheRestartAndDoesNotCountATry()
    {
        // #626 (lead 8086921417): msiexec 3010 is "waiting for a restart": not installed to the parent, no try used,
        // one log line update_reboot_required, and nothing downloaded or started again while it waits.
        // Mutants: calling 3010 installed; counting a try; downloading or installing again before the restart.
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
        Assert.Equal("downloaded", updater.Report()!.Result); // not "installed"
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_reboot_required build=5"));
        Assert.DoesNotContain(world.Log, entry => entry.StartsWith("event=updated", StringComparison.Ordinal));

        var fetches = world.Fetches;
        var downloads = world.Downloads;
        for (var i = 0; i < 3; i++)
        {
            world.Now += TimeSpan.FromDays(1);
            await updater.LookAsync();
        }
        Assert.Equal(fetches, world.Fetches);
        Assert.Equal(downloads, world.Downloads);
        Assert.Equal(1, world.Installs);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.NotNull(world.Store.Memory.RebootPending);
    }

    [Fact]
    public async Task AComputerClosedByItsParentWithAnUpdateReadyInstallsNothingUntilItIsOpenAgain()
    {
        // #241 (lead 8089801590, 8090257598; Ahmed 8089783684): Lock on, update ready -> nothing installed, no try, the
        // report stays `downloaded`, the page stays (Installs 0, nothing closed or started); Unlock -> the next look installs.
        // Mutants: installing while closed; using a try; hashing the held package every minute while closed; a log line a minute.
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.ClosedAnswers.Enqueue(true);   // Lock on
        world.ClosedAnswers.Enqueue(true);   // still locked at the next look
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();

        Assert.Equal(0, world.Installs);
        Assert.Empty(world.Installed);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Equal("downloaded", updater.Report()!.Result);
        Assert.Equal(1, world.Inspects);
        Assert.Null(world.Store.Memory.InstallingNow);
        Assert.DoesNotContain(world.Log, entry => entry.StartsWith("event=update_installing", StringComparison.Ordinal));
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_waiting reason=computer_closed"));

        world.Now += TimeSpan.FromMinutes(1); // next look, still closed
        await updater.LookAsync();
        Assert.Equal(0, world.Installs);
        Assert.Equal(1, world.Inspects);  // the held package is not read again every minute while closed
        Assert.Equal(1, world.Downloads);
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_waiting reason=computer_closed")); // one line, not one a minute

        world.Now += TimeSpan.FromMinutes(1); // Unlock: the next look installs the package already downloaded and checked
        await updater.LookAsync();
        Assert.Equal(1, world.Installs);
        Assert.Single(world.Installed);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Contains("event=update_installing build=5", world.Log);
    }

    [Fact]
    public async Task ALockArrivingBetweenTheTwoQuestionsInstallsNothingAndUsesNoTry()
    {
        // #241 (lead 8090257598, 8091638012): the question is asked before anything starts and once more right before msiexec.
        // Mutants: no second question; a try used; InstallingNow left behind (the next start would call it a failed try).
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.ClosedAnswers.Enqueue(false); // open when asked before anything starts
        world.ClosedAnswers.Enqueue(true);  // a Lock arrived before the installer starts
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();

        Assert.Equal(1, world.Installs); // the installer was entered ...
        Assert.Empty(world.Installed);   // ... asked once more, and started nothing
        Assert.Equal(2, world.ClosedQuestions);
        Assert.Null(world.Store.Memory.InstallingNow);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Equal("downloaded", updater.Report()!.Result);
        Assert.Contains("event=update_waiting reason=computer_closed", world.Log);

        world.Now += TimeSpan.FromMinutes(1); // the Lock is lifted: the next look installs
        await updater.LookAsync();
        Assert.Equal(2, world.Installs);
        Assert.Single(world.Installed);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Equal(4, world.ClosedQuestions); // one before anything starts and one right before msiexec, on each attempt
    }

    [Fact]
    public async Task AQuestionThatCannotBeAnsweredCountsAsClosedAndInstallsNothing()
    {
        // #241 (lead 8090257598): "If the answer can't be read, it counts as closed."
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.ClosedThrows = () => throw new InvalidOperationException("the service did not answer");
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.Equal(0, world.Installs);
        Assert.Empty(world.Installed);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Equal("downloaded", updater.Report()!.Result);
        Assert.Contains("event=update_waiting reason=computer_closed", world.Log);
    }

    [Fact]
    public async Task SomebodySignedInWithAnUpdateReadyInstallsNothingUntilTheyLeave()
    {
        // #626 / osra#241 (lead 8092905813, 8093386387 point 1; Ahmed 8093641876): no update runs while anybody is
        // signed in. Somebody signed in -> nothing installed, no try, the report stays `downloaded`, one log line
        // reason=somebody_signed_in (not one a minute); they leave -> the next look installs.
        // Mutants: installing while somebody is signed in; using a try; logging every minute.
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.SignedInAnswers.Enqueue(true); // somebody signed in, locked or in the background
        world.SignedInAnswers.Enqueue(true); // still there at the next look
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();

        Assert.Equal(0, world.Installs);
        Assert.Empty(world.Installed);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Equal("downloaded", updater.Report()!.Result);
        Assert.Equal(1, world.Inspects);
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_waiting reason=somebody_signed_in"));
        Assert.DoesNotContain(world.Log, entry => entry == "event=update_waiting reason=computer_closed");

        world.Now += TimeSpan.FromMinutes(1); // next look, still signed in: no second log line, the held file is not read again
        await updater.LookAsync();
        Assert.Equal(0, world.Installs);
        Assert.Equal(1, world.Inspects);
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_waiting reason=somebody_signed_in"));
        Assert.Equal(1, world.Downloads);

        world.Now += TimeSpan.FromMinutes(1); // they leave (sign out): the next look installs the held package
        await updater.LookAsync();
        Assert.Equal(1, world.Installs);
        Assert.Single(world.Installed);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Contains("event=update_installing build=5", world.Log);
    }

    [Fact]
    public async Task SomebodySigningInBetweenTheTwoQuestionsInstallsNothing()
    {
        // #626 (lead 8093386387 point 1): asked twice, like "closed" — before the installation starts and directly
        // before msiexec. Somebody can sign in in between: nothing starts, no try, InstallingNow cleared; the next look
        // (nobody signed in) installs.
        // Mutants: not asking the second time; counting a try; leaving InstallingNow behind.
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.SignedInAnswers.Enqueue(false); // nobody when asked before the installation starts
        world.SignedInAnswers.Enqueue(true);  // somebody signed in before msiexec would start
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();

        Assert.Equal(1, world.Installs); // the installer was entered ...
        Assert.Empty(world.Installed);   // ... asked once more, and started nothing
        Assert.Equal(2, world.SignedInQuestions);
        Assert.Null(world.Store.Memory.InstallingNow);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Equal("downloaded", updater.Report()!.Result);
        Assert.Contains("event=update_waiting reason=somebody_signed_in", world.Log);

        world.Now += TimeSpan.FromMinutes(1); // they sign out: the next look installs
        await updater.LookAsync();
        Assert.Equal(2, world.Installs);
        Assert.Single(world.Installed);
        Assert.Equal(0, world.Store.Memory.Tries);
    }

    [Fact]
    public async Task AQuestionAboutWhoIsSignedInThatCannotBeAnsweredCountsAsSignedIn()
    {
        // #626 (lead 8093386387 point 1): "A question that fails, or a session that can't be read, counts as signed in."
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.SignedInThrows = () => throw new InvalidOperationException("the sessions could not be read");
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.Equal(0, world.Installs);
        Assert.Empty(world.Installed);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Equal("downloaded", updater.Report()!.Result);
        Assert.Contains("event=update_waiting reason=somebody_signed_in", world.Log);
    }

    // #241 (lead 8098112970, 8098234719): a computer that nobody ever leaves — always signed in, only sleeping, or it
    // signs in by itself. The ready build is held from the first look where somebody was signed in; after three days
    // the parent reads `waiting_for_restart` for that build (what the parent has to do), one log line, and the updater
    // keeps looking: when the computer is left it installs. Mutants: reporting waiting after two days and 23 hours;
    // a second log line every minute; stopping the installs once the report changed.
    [Fact]
    public async Task AComputerThatIsNobodyLeavesReportsWaitingForRestartAfterThreeDays()
    {
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.SignedInThrows = () => true; // always somebody signed in
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();

        Assert.Equal(0, world.Installs);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Equal("downloaded", updater.Report()!.Result);
        var firstHeld = world.Now;
        Assert.Equal(5, world.Store.Memory.HeldBySignInBuild);
        Assert.Equal(firstHeld, world.Store.Memory.HeldBySignInSince);
        Assert.DoesNotContain(world.Log, entry => entry.StartsWith("event=update_held_signed_in", StringComparison.Ordinal));

        world.Now += TimeSpan.FromDays(3) - TimeSpan.FromMinutes(1);
        await updater.LookAsync();
        Assert.Equal("downloaded", updater.Report()!.Result);
        Assert.DoesNotContain(world.Log, entry => entry.StartsWith("event=update_held_signed_in", StringComparison.Ordinal));

        world.Now += TimeSpan.FromMinutes(1);
        await updater.LookAsync();
        Assert.Equal("waiting_for_restart", updater.Report()!.Result);
        Assert.Equal(5, updater.Report()!.Build);
        Assert.Null(updater.Report()!.Problem);
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_held_signed_in build=5"));
        Assert.Equal(0, world.Installs);
        Assert.Equal(0, world.Store.Memory.Tries);

        world.Now += TimeSpan.FromMinutes(1); // still signed in: one report, no second log line
        await updater.LookAsync();
        Assert.Equal("waiting_for_restart", updater.Report()!.Result);
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_held_signed_in build=5"));

        world.SignedInThrows = null; // the computer is left (or it restarts): the next look still installs
        world.Now += TimeSpan.FromMinutes(1);
        await updater.LookAsync();
        Assert.Equal(1, world.Installs);
        Assert.Single(world.Installed);
        Assert.Equal(0, world.Store.Memory.Tries);
    }

    // #241 (lead 8234719 precision on 8098112970): a short moment without anybody signed in in which it did not install
    // (here the computer was closed by a Lock) does not set the three days back to zero.
    // Mutants: clearing the hold when a look is blocked for another reason; starting the count again on the next signed-in look.
    [Fact]
    public async Task ASignedInHoldIsNotSetBackByAClosedOnlyLookInBetween()
    {
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.SignedInThrows = () => true;
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        var firstHeld = world.Now;
        Assert.Equal(firstHeld, world.Store.Memory.HeldBySignInSince);

        world.ClosedAnswers.Enqueue(true); // second look: the Lock stands, so nobody signed in is not the reason
        world.Now += TimeSpan.FromDays(2);
        await updater.LookAsync();
        Assert.Equal(0, world.Installs);
        Assert.Equal("downloaded", updater.Report()!.Result);
        Assert.Equal(firstHeld, world.Store.Memory.HeldBySignInSince);
        Assert.Equal(5, world.Store.Memory.HeldBySignInBuild);
        Assert.Contains("event=update_waiting reason=computer_closed", world.Log);

        world.Now += TimeSpan.FromDays(1); // three days after the first signed-in hold, not after the closed look
        await updater.LookAsync();
        Assert.Equal("waiting_for_restart", updater.Report()!.Result);
        Assert.Equal(5, updater.Report()!.Build);
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_held_signed_in build=5"));
    }

    // #241 (lead 8234719): "it runs until the build is installed or replaced". When a newer manifest replaces the held
    // build, the three days start again for that newer build.
    // Mutants: inheriting the older build's count; never resetting the build the count belongs to.
    [Fact]
    public async Task AReplacedBuildStartsTheThreeDaysAgain()
    {
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.SignedInThrows = () => true;
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.Equal(5, world.Store.Memory.HeldBySignInBuild);

        world.Now += TimeSpan.FromDays(2) + TimeSpan.FromHours(12);
        await updater.LookAsync();
        Assert.Equal("downloaded", updater.Report()!.Result);

        world.Answer = (WindowsUpdate626Vectors.M2KeyJson, WindowsUpdate626Vectors.M2KeySig); // build 7 replaces build 5
        world.Now += TimeSpan.FromHours(7);
        await updater.LookAsync();
        var replacedAt = world.Now;
        Assert.Equal(7, world.Store.Memory.HeldBySignInBuild);
        Assert.Equal(replacedAt, world.Store.Memory.HeldBySignInSince);
        Assert.Equal("downloaded", updater.Report()!.Result);
        Assert.Equal(7, updater.Report()!.Build);
        Assert.DoesNotContain(world.Log, entry => entry.StartsWith("event=update_held_signed_in", StringComparison.Ordinal));

        world.Now = replacedAt + TimeSpan.FromDays(3) - TimeSpan.FromMinutes(1);
        await updater.LookAsync();
        Assert.Equal("downloaded", updater.Report()!.Result);
        Assert.DoesNotContain(world.Log, entry => entry.StartsWith("event=update_held_signed_in", StringComparison.Ordinal));

        world.Now += TimeSpan.FromMinutes(1);
        await updater.LookAsync();
        Assert.Equal("waiting_for_restart", updater.Report()!.Result);
        Assert.Equal(7, updater.Report()!.Build);
        Assert.Contains("event=update_held_signed_in build=7", world.Log);
        Assert.DoesNotContain("event=update_held_signed_in build=5", world.Log);
    }

    // #241 (lead 8098112970 point 2, 8098234719 point 2): the three days count for the "signed in" hold and for a
    // session read that gives no answer ("can't be read"), not for Lock, SOS or ring, which keep their own report.
    // Mutant: counting the three days only for a clean "yes", never for an unreadable answer.
    [Fact]
    public async Task AnUnreadableSessionReadCountsForTheThreeDays()
    {
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.SignedInThrows = () => throw new InvalidOperationException("the sessions could not be read");
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.Equal("downloaded", updater.Report()!.Result);
        Assert.Equal(5, world.Store.Memory.HeldBySignInBuild);

        world.Now += TimeSpan.FromDays(3);
        await updater.LookAsync();
        Assert.Equal("waiting_for_restart", updater.Report()!.Result);
        Assert.Equal(5, updater.Report()!.Build);
        Assert.Contains("event=update_held_signed_in build=5", world.Log);
    }

    // #241 (lead 8100297407 point 2): when a new manifest cannot be saved, Restore() puts back both sign-in hold values
    // with the rest of the memory (it copies them now), so the three days still count from the original start for the
    // held build. Honest limit: Take() does not change the two hold values today, so this row guards the combined
    // behaviour (unsaved take + the three days) and is not a planted-fault row for the Restore() lines themselves.
    [Fact]
    public async Task AnUnsavedManifestPutsBackBothSignInHoldValues()
    {
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.SignedInThrows = () => true;
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        var heldAt = world.Now;
        Assert.Equal(heldAt, world.Store.Memory.HeldBySignInSince);
        Assert.Equal(5, world.Store.Memory.HeldBySignInBuild);

        // One hour before the three days are up a newer manifest arrives; the save after Take fails -> Restore(before).
        world.Now = heldAt + TimeSpan.FromDays(3) - TimeSpan.FromHours(1);
        world.Answer = (WindowsUpdate626Vectors.M2KeyJson, WindowsUpdate626Vectors.M2KeySig);
        world.Store.SaveAnswers.Enqueue(false);
        await updater.LookAsync();
        Assert.Equal(5, world.Store.Memory.NewestBuild);            // the take was not kept
        Assert.Equal(heldAt, world.Store.Memory.HeldBySignInSince); // the disk still has the original hold
        Assert.Equal(5, world.Store.Memory.HeldBySignInBuild);

        // The restored memory still counts from the original start: an hour later the three days are up.
        world.Now += TimeSpan.FromHours(1);
        await updater.LookAsync();
        Assert.Equal("waiting_for_restart", updater.Report()!.Result);
        Assert.Equal(5, updater.Report()!.Build);
        Assert.Contains("event=update_held_signed_in build=5", world.Log);
    }

    // #241 (lead 8099220451): a date set back must not hold the three-day count in the future. Held for two days, the
    // computer's date goes back 30 days: HeldBySignInSince is corrected to the new now and saved (Same compares it);
    // three days after the date went back the report is waiting_for_restart.
    // Mutant: Correct without the HeldBySignInSince line, or Same not comparing it -> the count stays 30 days ahead and
    // the report stays `downloaded` (planted fault: the row then fails at the last two asserts).
    [Fact]
    public async Task ADateSetBackDuringTheHoldDoesNotHoldTheThreeDaysInTheFuture()
    {
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.SignedInThrows = () => true;
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.Equal(world.Now, world.Store.Memory.HeldBySignInSince);

        world.Now += TimeSpan.FromDays(2);
        await updater.LookAsync();
        Assert.Equal("downloaded", updater.Report()!.Result);

        world.Now -= TimeSpan.FromDays(30); // the computer's date is set back
        await updater.LookAsync();
        Assert.Equal(world.Now, world.Store.Memory.HeldBySignInSince); // corrected to the new now and saved
        Assert.Equal(5, world.Store.Memory.HeldBySignInBuild);
        Assert.Equal("downloaded", updater.Report()!.Result);

        world.Now += TimeSpan.FromDays(3); // three days after the date went back
        await updater.LookAsync();
        Assert.Equal("waiting_for_restart", updater.Report()!.Result);
        Assert.Equal(5, updater.Report()!.Build);
        Assert.Contains("event=update_held_signed_in build=5", world.Log);
    }

    // #626/#241 (Codex 8094849353; lead 8094892012 points 1-3): after a late refusal the InstallingNow mark is cleared;
    // if that write fails, the disk still says an installation is under way. The updater reports the storage problem,
    // tries the clearance again at every look BEFORE anything else, and if the service restarts before a save
    // succeeds, the old build starts again: one interrupted attempt, one try, a day's wait — the safe side; "no try
    // used" is not promised for that case.
    // Mutants: ignoring the failed clear; asking or downloading before the retry succeeds; claiming zero tries across
    // a restart.
    [Fact]
    public async Task AClearingWriteThatFailsIsReportedAndRetriedBeforeAnythingElse()
    {
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.ClosedAnswers.Enqueue(false); // question 1 (before anything starts): open
        world.ClosedAnswers.Enqueue(true);  // question 2 (right before msiexec): a Lock arrived
        // Saves in this look: 1 accept the manifest, 2 the downloaded report, 3 the InstallingNow mark, 4 the clearance (fails).
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(false);
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();

        Assert.Empty(world.Installed);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.NotNull(world.Store.Memory.InstallingNow); // on the disk: the mark of an installation that never started
        Assert.Equal("storage", updater.Report()!.Problem!.Value.Code());
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_save_failed reason=storage"));
        Assert.Contains("event=update_waiting reason=computer_closed", world.Log);
        var fetches = world.Fetches;

        // Next look: the clearance is tried again first; it fails again -> storage reported, one log line, nothing
        // asked, downloaded or installed.
        world.Store.SaveAnswers.Enqueue(false);
        world.Now += TimeSpan.FromMinutes(1);
        await updater.LookAsync();
        Assert.Equal(fetches, world.Fetches);
        Assert.Equal(1, world.Installs);
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_save_failed reason=storage"));

        // The retry works: the clearance is on the disk, and the look goes on as usual (still closed: the question asks again).
        world.ClosedAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(true);
        world.Now += TimeSpan.FromMinutes(1);
        await updater.LookAsync();
        Assert.Null(world.Store.Memory.InstallingNow);
        Assert.Equal(1, world.Installs);
    }

    // #626/#241 (Codex 8099293099): the clearance of InstallingNow and a late sign-in hold are one pending write. A
    // sign-in between the two questions starts the hold; when that write fails, `storage` stays the report (not
    // overwritten by `downloaded` the same turn), the hold start stays in the memory the retry writes, and the retry
    // before anything else writes clearance and the original hold start together.
    // Mutants: clearing with one save and the hold with a second unchecked save that sets `downloaded` (storage lost
    // while the disk still says InstallingNow); starting the hold afresh at the retry.
    [Fact]
    public async Task ALateSignInHoldAndTheClearanceAreOnePendingWrite()
    {
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.SignedInAnswers.Enqueue(false); // question 1 (before anything starts): nobody signed in
        world.SignedInAnswers.Enqueue(true);  // question 2 (right before msiexec): somebody signed in
        // Saves in this look: 1 accept the manifest, 2 the downloaded report, 3 the InstallingNow mark, 4 the clearance and hold (fails).
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(false);
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        var heldAt = world.Now;

        Assert.Empty(world.Installed);
        Assert.Equal(1, world.Installs);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.NotNull(world.Store.Memory.InstallingNow); // the disk still has the mark: the clearance did not save
        Assert.Null(world.Store.Memory.HeldBySignInSince); // nor the hold
        Assert.Equal("storage", updater.Report()!.Problem!.Value.Code()); // not overwritten by `downloaded` the same turn
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_save_failed reason=storage"));
        Assert.Contains("event=update_waiting reason=somebody_signed_in", world.Log);
        var fetches = world.Fetches;

        // Next look: the one pending write is tried again before anything else; it fails again -> storage again, one log line.
        world.Store.SaveAnswers.Enqueue(false);
        world.Now += TimeSpan.FromMinutes(1);
        await updater.LookAsync();
        Assert.Equal(fetches, world.Fetches);
        Assert.Equal(1, world.Installs);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Equal("storage", updater.Report()!.Problem!.Value.Code());
        Assert.Equal(1, world.Log.Count(entry => entry == "event=update_save_failed reason=storage"));
        Assert.NotNull(world.Store.Memory.InstallingNow);

        // The retry works: clearance and the original hold start are on the disk together; the look goes on (still
        // signed in, so nothing more is installed). #241 (lead 8100127386; Codex 8100255630): the solved storage
        // failure is no longer the report — `downloaded` for the held build, here and after a fresh load.
        world.SignedInAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(true);
        world.Now += TimeSpan.FromMinutes(1);
        await updater.LookAsync();
        Assert.Null(world.Store.Memory.InstallingNow);
        Assert.Equal(heldAt, world.Store.Memory.HeldBySignInSince);
        Assert.Equal(5, world.Store.Memory.HeldBySignInBuild);
        Assert.Equal(1, world.Installs);
        Assert.Equal(0, world.Store.Memory.Tries);
        Assert.Equal("downloaded", updater.Report()!.Result);
        Assert.Equal(5, updater.Report()!.Build);
        var reloaded = world.Build();
        Assert.Equal("downloaded", reloaded.Report()!.Result);
        Assert.Equal(5, reloaded.Report()!.Build);
    }

    [Fact]
    public async Task ARestartBeforeAFailedClearanceWasSavedCountsAnInterruptedAttempt()
    {
        // The safe side of the same case (lead 8094892012 point 3): the service restarts before the clearance ever
        // saved, so the disk still holds the InstallingNow mark. The old build (4) starts 21 minutes later: the mark
        // ages into one interrupted attempt, one try, a day's wait — no "no try used" here.
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.ClosedAnswers.Enqueue(false);
        world.ClosedAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(false);
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.NotNull(world.Store.Memory.InstallingNow);
        Assert.Equal(0, world.Store.Memory.Tries);

        world.Now += TimeSpan.FromMinutes(21);
        var restarted = world.Build(runningBuild: 4);
        restarted.Started(); // running service older than the mark: the interrupted attempt stays
        Assert.NotNull(world.Store.Memory.InstallingNow);
        await restarted.LookAsync(); // the mark has aged: interrupted, one try
        Assert.Equal(1, world.Store.Memory.Tries);
        Assert.Equal(world.Now, world.Store.Memory.LastTry);
        Assert.Equal("failed", restarted.Report()!.Result);
        Assert.Equal("interrupted", restarted.Report()!.Problem!.Value.Code());
        Assert.Equal(1, world.Installs);
    }

    // #626 (Codex 8094906836; lead 8094892012 point 4, 8094927024): when the write of the RebootPending mark after
    // 3010 fails, the disk still holds the earlier InstallingNow mark. On the next start that mark alone must never
    // say "installed": installed is reported only when the running service, the tray's file and the service's file all
    // carry the build; an unreadable version (0) counts as old; running service new with a file old or unreadable is a
    // failed try; running service still old stays the interrupted attempt. All three new is the positive control.
    // Mutants: trusting the InstallingNow mark's build alone; treating an unreadable version as new.
    [Theory]
    [InlineData(5, 5, 5, "installed")]
    [InlineData(5, 4, 5, "failed")]
    [InlineData(5, 5, 4, "failed")]
    [InlineData(5, 0, 5, "failed")]
    [InlineData(5, 5, 0, "failed")]
    [InlineData(4, 5, 5, "interrupted")]
    public async Task AFailedWriteOfTheRestartMarkNeverReportsInstalledUnlessAllThreeBuildsAreNew(
        int serviceBuild, int trayBuild, int serviceFileBuild, string expected)
    {
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.InstallAnswers.Enqueue(InstallOutcome.RebootRequired);
        // Saves: 1 accept the manifest, 2 downloaded report, 3 InstallingNow mark, 4 the RebootPending mark (fails).
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(false);
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();

        Assert.Equal(1, world.Installs);
        Assert.Null(world.Store.Memory.RebootPending);    // the write failed
        Assert.NotNull(world.Store.Memory.InstallingNow); // the disk still says 3010 / installing for build 5
        Assert.Equal("storage", updater.Report()!.Problem!.Value.Code());
        Assert.Contains("event=update_save_failed reason=storage", world.Log);
        Assert.Contains("event=update_reboot_required build=5", world.Log);

        world.RunningBuild = serviceBuild;
        world.TrayExeBuild = trayBuild;
        world.ServiceExeBuild = serviceFileBuild;
        var restarted = world.Build(runningBuild: serviceBuild);
        restarted.Started();
        if (expected == "installed")
        {
            Assert.Equal("installed", restarted.Report()!.Result);
            Assert.Equal(serviceBuild, restarted.Report()!.Build);
            Assert.Equal(0, world.Store.Memory.Tries);
        }
        else if (expected == "failed")
        {
            Assert.Equal("failed", restarted.Report()!.Result);
            Assert.Equal(UpdateProblem.InstallerFailed, restarted.Report()!.Problem);
            Assert.Equal(1, world.Store.Memory.Tries);
        }
        else
        {
            // running service still old: the mark stays; 21 minutes on it is an interrupted attempt
            Assert.NotNull(world.Store.Memory.InstallingNow);
            world.Now += TimeSpan.FromMinutes(21);
            await restarted.LookAsync();
            Assert.Equal(1, world.Store.Memory.Tries);
            Assert.Equal("interrupted", restarted.Report()!.Problem!.Value.Code());
        }
    }

    [Fact]
    public async Task AFailedRestartMarkWriteIsRetriedBeforeTheEarlyWaitingReturnAndNothingIsFetched()
    {
        // #626 (Codex 8094906836; lead 8094927024): a failed RebootPending write is tried again at the next look before
        // the early return that waits for the restart; nothing is fetched or installed meanwhile.
        var world = new World { RunningBuild = 4, Answer = (WindowsUpdate626Vectors.ValidJson, WindowsUpdate626Vectors.ValidSig) };
        world.InstallAnswers.Enqueue(InstallOutcome.RebootRequired);
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(true);
        world.Store.SaveAnswers.Enqueue(false);
        var updater = world.Build();
        world.Now += TimeSpan.FromMinutes(11);
        await updater.LookAsync();
        Assert.Equal(1, world.Fetches);
        Assert.Equal(1, world.Installs);
        Assert.Null(world.Store.Memory.RebootPending);

        world.Store.SaveAnswers.Enqueue(true); // the retried write works
        world.Now += TimeSpan.FromMinutes(1);
        await updater.LookAsync();
        Assert.Equal(1, world.Fetches);
        Assert.Equal(1, world.Installs);
        Assert.Equal(5, world.Store.Memory.RebootPending!.Build);
        Assert.Null(world.Store.Memory.InstallingNow);
        // #241 (lead 8100127386; Codex 8100255630): the solved storage failure is no longer the report — a restart
        // waits for build 5, here and after a fresh load.
        Assert.Equal("waiting_for_restart", updater.Report()!.Result);
        Assert.Equal(5, updater.Report()!.Build);
        var reloaded = world.Build();
        Assert.Equal("waiting_for_restart", reloaded.Report()!.Result);
        Assert.Equal(5, reloaded.Report()!.Build);
    }

    [Fact]
    public async Task TheInstallerAsksOnceMoreDirectlyBeforeMsiexecRuns()
    {
        // #241 (lead 8091638012 point 4): the second question is asked directly before msiexec starts; nothing is closed
        // before it (the MSI closes the tray itself after the service stops), so a Lock arriving between the two
        // questions finds the page still up. Closed means msiexec is never started (InstallOutcome.Closed).
        // Mutants: asking after msiexec, not asking at all, or starting the MSI anyway.
        var calls = new List<string>();
        var answer = true;
        var outcome = await UpdateInstaller.InstallAsync(@"C:\ProgramData\OSRA\updates\pkg.msi",
            path => { calls.Add("msi"); return Task.FromResult(InstallOutcome.Installed); },
            () => { calls.Add("ask"); return answer; });
        Assert.Equal(InstallOutcome.Closed, outcome);
        Assert.Equal(new[] { "ask" }, calls);

        calls.Clear();
        answer = false;
        outcome = await UpdateInstaller.InstallAsync(@"C:\ProgramData\OSRA\updates\pkg.msi",
            path => { calls.Add("msi"); return Task.FromResult(InstallOutcome.Installed); },
            () => { calls.Add("ask"); return answer; });
        Assert.Equal(InstallOutcome.Installed, outcome);
        Assert.Equal(new[] { "ask", "msi" }, calls);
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

        /// <summary>#241: the answers to "is the computer closed now?", in order; an empty queue answers open.</summary>
        public Queue<bool> ClosedAnswers { get; } = new();
        public int ClosedQuestions { get; private set; }
        public Func<bool>? ClosedThrows { get; set; }

        /// <summary>#626: the answers to "is somebody signed in now?", in order; an empty queue answers nobody.</summary>
        public Queue<bool> SignedInAnswers { get; } = new();
        public int SignedInQuestions { get; private set; }
        public Func<bool>? SignedInThrows { get; set; }

        private bool NextClosed()
        {
            ClosedQuestions++;
            if (ClosedThrows is not null) return ClosedThrows();
            return ClosedAnswers.Count > 0 && ClosedAnswers.Dequeue();
        }

        private bool NextSignedIn()
        {
            SignedInQuestions++;
            if (SignedInThrows is not null) return SignedInThrows();
            return SignedInAnswers.Count > 0 && SignedInAnswers.Dequeue();
        }

        public WindowsUpdater Build(int? runningBuild = null) => new(new UpdateEnvironment(
            Channel,
            runningBuild ?? RunningBuild,
            Store,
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
            (manifest, path, isClosed, _) =>
            {
                Installs++;
                // #241: the installer asks once more right before msiexec.
                if (isClosed()) return Task.FromResult(InstallOutcome.Closed);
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
            IsComputerClosed = NextClosed,
            IsSomebodySignedIn = NextSignedIn,
        });
    }

    private sealed class FakeStore : IUpdateStore
    {
        public UpdateMemory Memory { get; set; } = new();
        public Dictionary<string, long> Packages { get; } = new();
        public bool SaveResult { get; set; } = true;

        /// <summary>#626/#241: per-call answers for Save (empty: <see cref="SaveResult"/>); false leaves the disk as it was.</summary>
        public Queue<bool> SaveAnswers { get; } = new();

        public UpdateMemory Load() => Memory.Clone();

        public bool Save(UpdateMemory memory)
        {
            var allowed = SaveAnswers.Count > 0 ? SaveAnswers.Dequeue() : SaveResult;
            if (!allowed) return false;
            Memory = memory.Clone();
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
