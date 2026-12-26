using System.Globalization;
using System.Text.Json;

namespace FamilyShield.Agent.Services.Update;

/// <summary>
/// What msiexec's answer means (#626): 0 installed; 3010 installed but a file waits for the restart, so the update waits
/// for the restart and is not "installed" to the parent yet; anything else failed. Closed (#241, #626): the service said the
/// computer is closed, or somebody is signed in, right before the installer would start, so nothing was started and
/// no try is used.
/// </summary>
public enum InstallOutcome
{
    Installed,
    RebootRequired,
    Failed,
    Closed,
}

/// <summary>Why an update was refused or failed. One name per reason, shared with the server (UPDATE_FAILURE_CODES).</summary>
public enum UpdateProblem
{
    BadSignature,
    BadManifest,
    WrongPlatform,
    ExpiredManifest,
    StaleManifest,
    BadUrl,
    Download,
    BadHash,
    WrongSigner,
    WrongPackage,
    InstallerFailed,
    WindowsTooOld,
    Storage,
    Interrupted,
    Other,
}

public static class UpdateProblemNames
{
    public static string Code(this UpdateProblem problem) => problem switch
    {
        UpdateProblem.BadSignature => "bad_signature",
        UpdateProblem.BadManifest => "bad_manifest",
        UpdateProblem.WrongPlatform => "wrong_platform",
        UpdateProblem.ExpiredManifest => "expired_manifest",
        UpdateProblem.StaleManifest => "stale_manifest",
        UpdateProblem.BadUrl => "bad_url",
        UpdateProblem.Download => "download",
        UpdateProblem.BadHash => "bad_hash",
        UpdateProblem.WrongSigner => "wrong_signer",
        UpdateProblem.WrongPackage => "wrong_package",
        UpdateProblem.InstallerFailed => "installer_failed",
        UpdateProblem.WindowsTooOld => "windows_too_old",
        UpdateProblem.Storage => "storage",
        UpdateProblem.Interrupted => "interrupted",
        _ => "other",
    };
}

/// <summary>Where the Windows build looks for updates and whose word it takes (ADR-0041 D4, #626).</summary>
public sealed record UpdateChannel(
    IReadOnlyDictionary<string, string> Keys,
    string Folder,
    string Name,
    IReadOnlyList<string> SignerThumbprints)
{
    public const string Host = "osratech.com";
    public const string Identifier = "OSRA Kids";
    public const int LargestPackage = 500_000_000;

    /// <summary>
    /// The two manifest public keys by keyId (64 hex each) and the SHA-256 thumbprints of up to two Authenticode
    /// signing certificates. Both lists are empty until the maintainer makes the keys and the certificate
    /// (ADR-0041 D4, #635): while either is empty the updater is off and asks nobody. Nothing here is a secret.
    /// </summary>
    public static UpdateChannel BuiltIn { get; } =
#if DEBUG
        new(new Dictionary<string, string>(), "/windows/staging/", "stable", []);
#else
        new(new Dictionary<string, string>(), "/windows/", "production", []);
#endif

    public bool IsOn => Keys.Count > 0 && SignerThumbprints.Count > 0;

    public Uri ManifestUrl => new($"https://{Host}{Folder}latest.json");
    public Uri SignatureUrl => new($"https://{Host}{Folder}latest.json.sig");

    /// <summary>Checked part by part, as the signing script and the Mac do: plain characters only, no query, no way up.</summary>
    public bool AcceptsPackage(string address)
    {
        var start = $"https://{Host}{Folder}";
        if (string.IsNullOrEmpty(address) || !address.StartsWith(start, StringComparison.Ordinal) ||
            !address.EndsWith(".msi", StringComparison.Ordinal)) return false;
        var name = address[start.Length..];
        if (name.Length == 0 || !(char.IsAsciiLetterOrDigit(name[0]) || name[0] is '_' or '-')) return false;
        foreach (var c in name)
        {
            if (!(char.IsAsciiLetterOrDigit(c) || c is '.' or '_' or '-')) return false;
        }
        return true;
    }
}

/// <summary>`latest.json`, which package is the newest OSRA Kids for Windows.</summary>
public sealed record UpdateManifest(
    int Schema,
    string Platform,
    string KeyId,
    string Version,
    int Build,
    string Url,
    long Size,
    string Sha256,
    bool Urgent,
    DateTimeOffset ReleasedAt,
    DateTimeOffset ExpiresAt)
{
    public const int LargestBuild = 9999;

    /// <summary>
    /// The signature is over the exact bytes, so nothing is read from them before it holds. `keyId` is read from the
    /// signed bytes afterwards and must name the key that signed them. Mirrors the Mac's UpdateManifest.read.
    /// </summary>
    public static UpdateManifest Read(byte[] json, byte[] signature, UpdateChannel channel, DateTimeOffset now)
    {
        if (channel.Keys.Count == 0 || signature.Length == 0) throw new UpdateProblemException(UpdateProblem.BadSignature);
        var signedBy = channel.Keys.FirstOrDefault(pair => Verifies(pair.Value, json, signature)).Key;
        if (signedBy is null) throw new UpdateProblemException(UpdateProblem.BadSignature);

        JsonDocument document;
        try
        {
            document = JsonDocument.Parse(json);
        }
        catch (JsonException)
        {
            throw new UpdateProblemException(UpdateProblem.BadManifest);
        }
        using (document)
        {
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) throw new UpdateProblemException(UpdateProblem.BadManifest);
            // First, and alone: another platform's manifest may have other fields.
            if (!root.TryGetProperty("platform", out var platformElement) || platformElement.ValueKind != JsonValueKind.String ||
                platformElement.GetString() != "windows") throw new UpdateProblemException(UpdateProblem.WrongPlatform);

            if (!root.TryGetProperty("schema", out var schema) || schema.ValueKind != JsonValueKind.Number ||
                !schema.TryGetInt32(out var schemaValue) || schemaValue != 1 ||
                !root.TryGetProperty("keyId", out var keyId) || keyId.ValueKind != JsonValueKind.String ||
                !root.TryGetProperty("version", out var version) || version.ValueKind != JsonValueKind.String ||
                !root.TryGetProperty("build", out var buildElement) || buildElement.ValueKind != JsonValueKind.Number ||
                !buildElement.TryGetInt32(out var build) ||
                !root.TryGetProperty("url", out var url) || url.ValueKind != JsonValueKind.String ||
                !root.TryGetProperty("size", out var sizeElement) || sizeElement.ValueKind != JsonValueKind.Number ||
                !sizeElement.TryGetInt64(out var size) ||
                !root.TryGetProperty("sha256", out var sha) || sha.ValueKind != JsonValueKind.String ||
                !root.TryGetProperty("urgent", out var urgent) || urgent.ValueKind is not (JsonValueKind.True or JsonValueKind.False) ||
                !root.TryGetProperty("releasedAt", out var released) || released.ValueKind != JsonValueKind.String ||
                !root.TryGetProperty("expiresAt", out var expires) || expires.ValueKind != JsonValueKind.String)
                throw new UpdateProblemException(UpdateProblem.BadManifest);

            var versionText = version.GetString() ?? "";
            var parts = versionText.Split('.');
            if (parts.Length != 3 || parts.Any(part => part.Length is < 1 or > 4 || !part.All(char.IsAsciiDigit)) ||
                !int.TryParse(parts[2], out var third) || third != build)
                throw new UpdateProblemException(UpdateProblem.BadManifest);
            if (build < 1 || build > UpdateManifest.LargestBuild) throw new UpdateProblemException(UpdateProblem.BadManifest);
            if (size < 1 || size > UpdateChannel.LargestPackage) throw new UpdateProblemException(UpdateProblem.BadManifest);
            var shaText = sha.GetString() ?? "";
            if (shaText.Length != 64 || !shaText.All(c => char.IsAsciiHexDigitLower(c) || char.IsAsciiDigit(c)))
                throw new UpdateProblemException(UpdateProblem.BadManifest);
            // #626 (Ahmed 8089783458 point 1): one exact UTC format, read with the invariant culture, so the computer's
            // region or calendar (ar-SA, th-TH) cannot move or break a date; a time without its zone is refused.
            if (!TryReadUtc(released.GetString(), out var releasedAt) ||
                !TryReadUtc(expires.GetString(), out var expiresAt))
                throw new UpdateProblemException(UpdateProblem.BadManifest);

            var manifest = new UpdateManifest(1, "windows", keyId.GetString()!, versionText, build, url.GetString()!,
                size, shaText, urgent.GetBoolean(), releasedAt, expiresAt);
            if (manifest.ReleasedAt >= manifest.ExpiresAt) throw new UpdateProblemException(UpdateProblem.BadManifest);
            if (manifest.KeyId != signedBy) throw new UpdateProblemException(UpdateProblem.BadSignature);
            if (now >= manifest.ExpiresAt) throw new UpdateProblemException(UpdateProblem.ExpiredManifest);
            if (!channel.AcceptsPackage(manifest.Url)) throw new UpdateProblemException(UpdateProblem.BadUrl);
            return manifest;
        }
    }

    /// <summary>The one UTC format both sides use: written for the report, read for the manifest, always invariant.</summary>
    public const string UtcFormat = "yyyy-MM-dd'T'HH:mm:ss.fff'Z'";

    /// <summary>The instant in <see cref="UtcFormat"/>, invariant culture, never the computer's calendar.</summary>
    public static string Utc(DateTimeOffset at) => at.UtcDateTime.ToString(UtcFormat, CultureInfo.InvariantCulture);

    /// <summary>Reads exactly <see cref="UtcFormat"/> with the invariant culture; anything else (no zone, other formats) is refused.</summary>
    public static bool TryReadUtc(string? text, out DateTimeOffset value)
    {
        value = default;
        return text is not null && DateTimeOffset.TryParseExact(text, UtcFormat, CultureInfo.InvariantCulture,
            DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out value);
    }

    private static bool Verifies(string hex, byte[] json, byte[] signature)
    {
        var key = Hex(hex);
        return key is not null && Ed25519.Verify(json, signature, key);
    }

    internal static byte[]? Hex(string? text)
    {
        if (string.IsNullOrEmpty(text) || text.Length % 2 != 0) return null;
        var bytes = new byte[text.Length / 2];
        for (var i = 0; i < bytes.Length; i++)
        {
            if (!byte.TryParse(text.AsSpan(i * 2, 2), System.Globalization.NumberStyles.AllowHexSpecifier,
                    System.Globalization.CultureInfo.InvariantCulture, out bytes[i])) return null;
        }
        return bytes;
    }
}

public sealed class UpdateProblemException(UpdateProblem problem) : Exception(problem.Code())
{
    public UpdateProblem Problem { get; } = problem;
}

/// <summary>The `update` block of the normal report (ADR-0060): how the last check ended. No path, no name.</summary>
public sealed record UpdateReport(DateTimeOffset At, string Result, UpdateProblem? Problem, int? Build)
{
    public static UpdateReport UpToDate(DateTimeOffset at) => new(at, "up_to_date", null, null);
    public static UpdateReport Downloaded(DateTimeOffset at, int build) => new(at, "downloaded", null, build);
    public static UpdateReport Installed(DateTimeOffset at, int build) => new(at, "installed", null, build);

    /// <summary>
    /// #626 follow-up 3 (Ahmed 8089783458 point 3): msiexec answered 3010, so the update waits for the restart of
    /// Windows. Its own result, not `downloaded` and not `installed`; <c>build</c> is the build it waits on.
    /// </summary>
    public static UpdateReport WaitingForRestart(DateTimeOffset at, int build) => new(at, "waiting_for_restart", null, build);

    public static UpdateReport Failed(DateTimeOffset at, UpdateProblem problem, int? build) => new(at, "failed", problem, build);

    public Dictionary<string, object?> Json(string channel)
    {
        var json = new Dictionary<string, object?>
        {
            ["channel"] = channel,
            ["lastCheckAt"] = UpdateManifest.Utc(At),
            ["lastResult"] = Result,
        };
        if (Problem is { } problem) json["failureCode"] = problem.Code();
        if (Build is { } build) json["build"] = build;
        return json;
    }

}

/// <summary>What the updater remembers between starts of the service. Freeze: the newest manifest ever taken.</summary>
public sealed class UpdateMemory
{
    public int NewestBuild { get; set; }
    public DateTimeOffset NewestRelease { get; set; } = DateTimeOffset.MinValue;
    public DateTimeOffset FirstSeen { get; set; } = DateTimeOffset.MinValue;
    public int Tries { get; set; }
    public DateTimeOffset LastTry { get; set; } = DateTimeOffset.MinValue;
    public UpdateReport? Last { get; set; }
    public Installing? InstallingNow { get; set; }

    /// <summary>Set when msiexec ended with 3010: the update waits for the restart (#626, #2287 lead 8072845483/8086921417).</summary>
    public RebootWaiting? RebootPending { get; set; }

    /// <summary>
    /// #241 (lead 8098112970, 8098234719): when this build was first held because somebody was signed in (or a session
    /// could not be read). The count runs until that build is installed or replaced; a moment without anybody signed in
    /// in which it did not install does not set it back.
    /// </summary>
    public DateTimeOffset? HeldBySignInSince { get; set; }

    /// <summary>The build <see cref="HeldBySignInSince"/> belongs to.</summary>
    public int? HeldBySignInBuild { get; set; }

    public UpdateMemory Clone()
    {
        return new UpdateMemory
        {
            NewestBuild = NewestBuild, NewestRelease = NewestRelease, FirstSeen = FirstSeen, Tries = Tries,
            LastTry = LastTry, Last = Last,
            InstallingNow = InstallingNow is { } i ? new Installing { Build = i.Build, Sha256 = i.Sha256, StartedAt = i.StartedAt } : null,
            RebootPending = RebootPending is { } r ? new RebootWaiting { Build = r.Build, Sha256 = r.Sha256 } : null,
            HeldBySignInSince = HeldBySignInSince, HeldBySignInBuild = HeldBySignInBuild,
        };
    }

    public sealed class Installing
    {
        public int Build { get; set; }
        public string Sha256 { get; set; } = "";
        public DateTimeOffset StartedAt { get; set; }
    }

    public sealed class RebootWaiting
    {
        public int Build { get; set; }
        public string Sha256 { get; set; } = "";
    }

    public void Take(UpdateManifest manifest, DateTimeOffset now)
    {
        if (manifest.Build < NewestBuild || manifest.ReleasedAt < NewestRelease)
            throw new UpdateProblemException(UpdateProblem.StaleManifest);
        if (manifest.Build > NewestBuild)
        {
            NewestBuild = manifest.Build;
            FirstSeen = now;
            LastTry = DateTimeOffset.MinValue;
        }
        if (manifest.ReleasedAt > NewestRelease) Tries = 0;
        if (manifest.ReleasedAt > NewestRelease) NewestRelease = manifest.ReleasedAt;
    }

    public void Correct(DateTimeOffset now)
    {
        if (FirstSeen > now) FirstSeen = now;
        if (LastTry > now) LastTry = now;
        // #241 (lead 8099220451): a date set back must not hold the three-day count in the future; a count in the future
        // would keep the parent from ever hearing about it.
        if (HeldBySignInSince > now) HeldBySignInSince = now;
    }

    public void Failed(UpdateProblem problem, DateTimeOffset now)
    {
        Tries += 1;
        LastTry = now;
        Last = UpdateReport.Failed(now, problem, NewestBuild > 0 ? NewestBuild : null);
    }
}

public static class UpdatePolicy
{
    public static readonly TimeSpan AskEvery = TimeSpan.FromHours(6);
    public static readonly TimeSpan RestAfterStart = TimeSpan.FromMinutes(10);
    public const int MostTries = 3;
    public static readonly TimeSpan TryAgainAfter = TimeSpan.FromDays(1);
    public static readonly TimeSpan LongestInstall = TimeSpan.FromMinutes(20);

    /// <summary>Three failed installs of one manifest, a day apart, then it waits for the next manifest.</summary>
    public static bool MayTry(UpdateMemory memory, DateTimeOffset now) =>
        memory.Tries < MostTries && now - memory.LastTry >= TryAgainAfter;

    /// <summary>
    /// Nil while the install may still be at work. After a power cut nobody is left to say how it ended; a date
    /// before the start means the clock was set back.
    /// </summary>
    public static UpdateProblem? Ended(UpdateMemory.Installing installing, DateTimeOffset now)
    {
        var age = now - installing.StartedAt;
        return age >= TimeSpan.Zero && age < LongestInstall ? null : UpdateProblem.Interrupted;
    }
}
