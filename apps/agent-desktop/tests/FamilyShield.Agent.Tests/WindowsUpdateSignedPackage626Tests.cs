using System.Security.Cryptography;
using FamilyShield.Agent.Services.Update;
using Xunit;

namespace FamilyShield.Agent.Tests;

/// <summary>
/// #626 (Ahmed 8089783458 point 2): a real MSI signed by a test certificate the machine trusts, run in the CI step
/// "Signed package check". WinVerifyTrust is the piece the faked rows cannot prove: the right signer passes, another
/// trusted signer is refused, an unsigned file is refused, one byte changed is refused. Without
/// OSRA_REQUIRE_SIGNED_PACKAGE=1 (a normal unit-test run, no signed package present) the rows do nothing.
/// </summary>
public sealed class WindowsUpdateSignedPackage626Tests
{
    private static string? Env(string name) => Environment.GetEnvironmentVariable(name);

    private static bool Required => Env("OSRA_REQUIRE_SIGNED_PACKAGE") == "1";

    private static UpdateChannel ChannelFor(string signerSha256) =>
        new(new Dictionary<string, string>(), "/windows/", "production", [signerSha256]);

    private static UpdateManifest ManifestFor(string path)
    {
        var file = new FileInfo(path);
        Assert.True(Path.IsPathRooted(path), "the script passes absolute paths: the rows run from the test's bin folder");
        using var stream = File.OpenRead(path);
        var sha = Convert.ToHexString(SHA256.HashData(stream)).ToLowerInvariant();
        var version = Env("OSRA_TEST_VERSION")!;
        var build = int.Parse(Env("OSRA_TEST_BUILD")!, System.Globalization.CultureInfo.InvariantCulture);
        return new UpdateManifest(1, "windows", "m1", version, build,
            $"https://osratech.com/windows/OSRA-Kids-{version}-win-x64-signed.msi", file.Length, sha, false,
            new DateTimeOffset(2026, 12, 26, 0, 0, 0, TimeSpan.Zero), new DateTimeOffset(2027, 1, 26, 0, 0, 0, TimeSpan.Zero));
    }

    [Fact]
    public void TheSignedPackageInputsAreSetWhenRequired()
    {
        // Mutant: the workflow forgets a variable -> the rows below would pass by doing nothing; the sentinel makes it red.
        if (!Required) return;
        foreach (var name in new[]
                 {
                     "OSRA_TEST_MSI_SIGNED", "OSRA_TEST_MSI_OTHER_SIGNED", "OSRA_TEST_MSI_UNSIGNED",
                     "OSRA_TEST_MSI_TAMPERED", "OSRA_TEST_SIGNER_A", "OSRA_TEST_VERSION", "OSRA_TEST_BUILD",
                 })
        {
            Assert.False(string.IsNullOrWhiteSpace(Env(name)), name);
        }
    }

    [Fact]
    public void ARealSignedMsiWithThePinnedSignerPassesInspect()
    {
        // Mutant: WinVerifyTrust or the signer reading broken for .msi -> every real update would be refused.
        if (!Required) return;
        var path = Env("OSRA_TEST_MSI_SIGNED")!;
        var signer = Env("OSRA_TEST_SIGNER_A")!.ToLowerInvariant();
        Assert.Null(UpdateInstaller.Inspect(ChannelFor(signer), ManifestFor(path), path));
    }

    [Fact]
    public void AnotherTrustedSignerIsRefused()
    {
        // Both test certificates are trusted by this machine; only the pinned thumbprint may install.
        if (!Required) return;
        var path = Env("OSRA_TEST_MSI_OTHER_SIGNED")!;
        var allowed = Env("OSRA_TEST_SIGNER_A")!.ToLowerInvariant();
        Assert.Equal(UpdateProblem.WrongSigner, UpdateInstaller.Inspect(ChannelFor(allowed), ManifestFor(path), path));
    }

    [Fact]
    public void AnUnsignedMsiIsRefused()
    {
        if (!Required) return;
        var path = Env("OSRA_TEST_MSI_UNSIGNED")!;
        var allowed = Env("OSRA_TEST_SIGNER_A")!.ToLowerInvariant();
        Assert.Equal(UpdateProblem.WrongSigner, UpdateInstaller.Inspect(ChannelFor(allowed), ManifestFor(path), path));
    }

    [Fact]
    public void OneByteChangedInASignedMsiIsRefused()
    {
        // The manifest's hash matches the changed file, so only the broken signature stands between it and install.
        if (!Required) return;
        var signed = Env("OSRA_TEST_MSI_SIGNED")!;
        var path = Env("OSRA_TEST_MSI_TAMPERED")!;
        var allowed = Env("OSRA_TEST_SIGNER_A")!.ToLowerInvariant();
        Assert.NotEqual(Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(signed))),
            Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(path))));
        Assert.Equal(UpdateProblem.WrongSigner, UpdateInstaller.Inspect(ChannelFor(allowed), ManifestFor(path), path));
    }
}
