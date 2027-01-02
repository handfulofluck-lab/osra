using System.Security.AccessControl;
using System.Security.Principal;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace FamilyShield.Agent.Services;

/// <summary>The pairing file is there, but what it says is not known. That is never the same as "not paired".</summary>
public sealed class PairingFileException(string message, Exception? inner = null) : IOException(message, inner)
{
    /// <summary>The file and its copy are both damaged, so waiting does not help. False when another program holds one of them.</summary>
    public bool Damaged { get; init; }
}

/// <summary>
/// Persistent agent identity (§14.3), stored as JSON beside the executable. The file is a source of
/// identity claims, not trusted endpoint, rule or enforcement configuration. Only Debug permits
/// environment overrides. On an installed computer only SYSTEM and administrators may read it (#1133): the service
/// owns it, and the tray asks the service. <see cref="ParentPin"/> is stored only as a salted PBKDF2-HMAC-SHA256 hash.
/// </summary>
public sealed class AgentConfig
{
    /// <summary>Config file name, written next to the exe (AppContext.BaseDirectory).</summary>
    public const string FileName = "agent.config.json";

    /// <summary>
    /// A second copy beside it, under the same protection, for the day the first one is damaged. It is never older than the
    /// pairing: it goes before the file changes, and comes back after it.
    /// </summary>
    public const string CopyName = "agent.config.copy.json";

    private static readonly object Files = new();

    /// <summary>The only API address a Release build may use.</summary>
    public const string ProductionApiBase = "https://api.osratech.com";

    /// <summary>Whether this loaded configuration may use legacy environment overrides.</summary>
    [JsonIgnore]
    public bool AllowEnvironmentOverrides { get; private set; }

    // A developer runs both programs without administrator rights, and could not read a protected file back.
#if DEBUG
    internal const bool ProtectsFile = false;
#else
    internal const bool ProtectsFile = true;
#endif

    private static readonly JsonSerializerOptions LoadOptions = new(JsonSerializerDefaults.Web);
    private static readonly JsonSerializerOptions SaveOptions = new(JsonSerializerDefaults.Web) { WriteIndented = true };

    /// <summary>API address selected by the explicit Debug override or the compiled production constant.</summary>
    public string? ApiBase { get; set; }

    /// <summary>Device JWT issued by POST /v1/devices/pair/claim.</summary>
    public string? DeviceJwt { get; set; }

    /// <summary>This device's server-side id.</summary>
    public string? DeviceId { get; set; }

    /// <summary>Opaque local pairing generation used to fence persisted state and late replies.</summary>
    public string? LocalEnrollmentId { get; set; }

    /// <summary>The child this device enforces rules for.</summary>
    public string? ChildId { get; set; }

    /// <summary>Shared HMAC secret returned by pair/claim; signs /internal calls (alerts).</summary>
    public string? HmacSecret { get; set; }

    /// <summary>
    /// Per-install parent PIN hash (<c>pbkdf2$120000$&lt;salt&gt;$&lt;hash&gt;</c>), established at
    /// pairing and stored in this file for the service, which checks each entry. Lock, bedtime and screen-time refuse to arm
    /// without a valid stored hash. Any legacy plaintext PIN in the file is hashed and rewritten
    /// on first run; Debug-only <c>DESKTOP_PARENT_PIN</c> adoption also stores only the hash.
    /// </summary>
    public string? ParentPin { get; set; }

    /// <summary>
    /// Whether the service filters websites for the whole computer (#624). Release always does; a child-writable
    /// file cannot disable enforcement. Only Debug reads FS_WEB_FILTER.
    /// </summary>
    public bool EnforceWebFilter { get; set; } = true;

    /// <summary>
    /// Creates an unpaired transport configuration for the service host before pairing completes.
    /// Release (<paramref name="allowEnvironmentOverrides"/> = false) stays pinned to
    /// <see cref="ProductionApiBase"/> with <see cref="EnforceWebFilter"/> enabled.
    /// Debug (<paramref name="allowEnvironmentOverrides"/> = true) honors <c>API_BASE</c> and
    /// <c>FS_WEB_FILTER</c> from the environment so the first paired session uses the
    /// configured test endpoint without a service restart (#1782).
    /// </summary>
    public static AgentConfig CreateUnpairedTransport(bool allowEnvironmentOverrides)
    {
        var config = new AgentConfig
        {
            AllowEnvironmentOverrides = allowEnvironmentOverrides,
            ApiBase = ProductionApiBase,
            EnforceWebFilter = true,
        };
        if (allowEnvironmentOverrides)
        {
            ApplyEnvironmentTransportOverrides(config);
        }
        return config;
    }

    private static void ApplyEnvironmentTransportOverrides(AgentConfig config)
    {
        var apiBaseEnv = Environment.GetEnvironmentVariable("API_BASE");
        config.ApiBase = string.IsNullOrWhiteSpace(apiBaseEnv) ? ProductionApiBase : apiBaseEnv;
        var filterEnv = Environment.GetEnvironmentVariable("FS_WEB_FILTER") ??
                          Environment.GetEnvironmentVariable("FS_WEB_FILTER", EnvironmentVariableTarget.User);
        if (!string.IsNullOrWhiteSpace(filterEnv))
        {
            config.EnforceWebFilter = !string.Equals(filterEnv, "0", StringComparison.OrdinalIgnoreCase) &&
                                    !string.Equals(filterEnv, "false", StringComparison.OrdinalIgnoreCase);
        }
    }

    /// <summary>
    /// Reads identity claims from <paramref name="exeDir"/>/<see cref="FileName"/>. Endpoint and
    /// filter configuration never come from that file. Environment overrides are considered only
    /// when <paramref name="allowEnvironmentOverrides"/> is explicitly true (the Debug host).
    /// The first file counts, and its copy only while the first one says nothing. A damaged or missing one is written again.
    /// Null means one thing only: there is neither, so this computer is not paired.
    /// </summary>
    /// <exception cref="PairingFileException">There is a file, and what it says is not known.</exception>
    public static AgentConfig? Load(string exeDir, bool allowEnvironmentOverrides)
    {
        lock (Files) return LoadLocked(exeDir, allowEnvironmentOverrides);
    }

    /// <summary>Whether there is a file or a copy. Every account may see that, and only the service may read them.</summary>
    public static bool Exists(string exeDir) => File.Exists(Path.Combine(exeDir, FileName)) || File.Exists(Path.Combine(exeDir, CopyName));

    /// <param name="Text">Null: there is no file, or it could not be read.</param>
    /// <param name="Config">Null: it says nothing.</param>
    private sealed record Stored(string? Text = null, AgentConfig? Config = null, Exception? Held = null)
    {
        public bool HasIdentity => !string.IsNullOrWhiteSpace(Config?.DeviceJwt);
    }

    private static Stored ReadStored(string path)
    {
        string text;
        try
        {
            text = File.ReadAllText(path);
        }
        catch (Exception ex) when (ex is FileNotFoundException or DirectoryNotFoundException)
        {
            return new Stored();
        }
        catch (Exception ex)
        {
            return new Stored(Held: ex);
        }
        try
        {
            return new Stored(text, JsonSerializer.Deserialize<AgentConfig>(text, LoadOptions));
        }
        catch (JsonException)
        {
            return new Stored(text);
        }
    }

    private static AgentConfig? LoadLocked(string exeDir, bool allowEnvironmentOverrides)
    {
        var first = ReadStored(Path.Combine(exeDir, FileName));
        var copy = ReadStored(Path.Combine(exeDir, CopyName));
        var used = first.HasIdentity || !copy.HasIdentity ? first : copy;
        var hasFile = first.Text is not null || copy.Text is not null;
        if (!used.HasIdentity)
        {
            if ((first.Held ?? copy.Held) is { } held) throw new PairingFileException("The pairing file cannot be read now.", held);
            if (hasFile && used.Config is null) throw new PairingFileException("The pairing file is damaged.") { Damaged = true };
        }

        var config = used.Config ?? new AgentConfig();
        config.AllowEnvironmentOverrides = allowEnvironmentOverrides;
        config.ApiBase = ProductionApiBase;
        config.EnforceWebFilter = true;
        var fileHadIdentity = !string.IsNullOrWhiteSpace(config.DeviceJwt);

        // W1b migration (#1115): hash any legacy plaintext PIN in the config file on first run in
        // both Release and Debug, and remove invalid / legacy 0000 values from disk.
        var migratedPin = ParentPinPolicy.MigrateToStoredHash(config.ParentPin, out var pinMigrated);
        if (pinMigrated)
        {
            config.ParentPin = migratedPin;
            if (fileHadIdentity)
            {
                TryPersistMigratedPin(config, exeDir);
            }
        }
        else if (used.HasIdentity)
        {
            WriteAgain(first, FileName);
            WriteAgain(copy, CopyName);
        }

        if (!allowEnvironmentOverrides) return PairedOrNull();

        ApplyEnvironmentTransportOverrides(config);
        config.DeviceJwt = Environment.GetEnvironmentVariable("DEVICE_JWT") ?? config.DeviceJwt;
        config.DeviceId = Environment.GetEnvironmentVariable("DEVICE_ID") ?? config.DeviceId;
        config.ChildId = Environment.GetEnvironmentVariable("CHILD_ID") ?? config.ChildId;
        config.HmacSecret = Environment.GetEnvironmentVariable("INTERNAL_HMAC_SECRET") ?? config.HmacSecret;

        // Legacy Debug migration: adopt the PIN once as a PBKDF2 hash, never create an env-only identity file.
        var resolvedPin = ParentPinPolicy.ResolveToStoredHash(
            config.ParentPin, Environment.GetEnvironmentVariable(ParentPinPolicy.EnvVar), out var envPinChanged);
        if (envPinChanged)
        {
            config.ParentPin = resolvedPin;
            if (fileHadIdentity)
            {
                TryPersistMigratedPin(config, exeDir);
            }
        }

        return PairedOrNull();

        AgentConfig? PairedOrNull() =>
            !string.IsNullOrWhiteSpace(config.DeviceJwt) ? config
            : hasFile ? throw new PairingFileException("The pairing file holds no pairing.") { Damaged = true }
            : null;

        void WriteAgain(Stored stored, string name)
        {
            if (stored.Held is not null || stored.Text == used.Text) return;
            try
            {
                Write(Path.Combine(exeDir, name), used.Text!, Replace, ProtectsFile);
            }
            catch (Exception ex)
            {
                // The pairing is known, so OSRA works. The next look at the file tries again.
                Console.Error.WriteLine($"OSRA: could not write {name} again: {ex.Message}");
            }
        }
    }

    /// <summary>
    /// Copies the identity claims once for the privileged service. PIN, rules and other UI or
    /// enforcement configuration are not carried across this boundary.
    /// </summary>
    public AgentConfig ForService() => new()
    {
        ApiBase = AllowEnvironmentOverrides ? ApiBase : ProductionApiBase,
        DeviceJwt = DeviceJwt,
        DeviceId = DeviceId,
        LocalEnrollmentId = LocalEnrollmentId,
        ChildId = ChildId,
        HmacSecret = HmacSecret,
        ParentPin = null,
        EnforceWebFilter = AllowEnvironmentOverrides ? EnforceWebFilter : true,
        AllowEnvironmentOverrides = AllowEnvironmentOverrides,
    };

    /// <summary>Copies only the paired identity claims, never endpoint, rule or PIN configuration.</summary>
    public void UpdateIdentityFrom(AgentConfig source)
    {
        DeviceJwt = source.DeviceJwt;
        DeviceId = source.DeviceId;
        LocalEnrollmentId = source.LocalEnrollmentId;
        ChildId = source.ChildId;
        HmacSecret = source.HmacSecret;
    }

    /// <summary>
    /// Writes indented JSON to <paramref name="exeDir"/>/<see cref="FileName"/>; skips the write
    /// when the content is unchanged (avoids rewrite churn). Any plaintext <see cref="ParentPin"/>
    /// is hashed in place before serialization so a plaintext PIN is never written to disk.
    /// Returns true when the file was written.
    /// </summary>
    public bool Save(string exeDir) => Save(exeDir, Replace);

    private static void Replace(string temp, string path) => File.Move(temp, path, overwrite: true);

    /// <summary>
    /// Puts a file that is already there under the protection a new one gets; an earlier version wrote it without.
    /// The service does this at each start, before it reads the file.
    /// </summary>
    public static void Protect(string exeDir)
    {
        foreach (var name in new[] { FileName, CopyName })
        {
            var file = new FileInfo(Path.Combine(exeDir, name));
            if (file.Exists) file.SetAccessControl(OnlyTheService());
        }
    }

    private static FileSecurity OnlyTheService()
    {
        var security = FileDesktopRestrictionStore.ProtectedFile();
        // An owner may always change the permissions, so the owner is not a person's own account either.
        security.SetOwner(new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null));
        return security;
    }

    internal bool Save(string exeDir, Action<string, string> replace, bool protect = ProtectsFile)
    {
        if (ParentPin is not null && !ParentPinPolicy.IsStoredHash(ParentPin))
        {
            ParentPin = ParentPinPolicy.MigrateToStoredHash(ParentPin, out _);
        }
        var path = Path.Combine(exeDir, FileName);
        var copy = Path.Combine(exeDir, CopyName);
        var json = JsonSerializer.Serialize(this, SaveOptions);
        lock (Files)
        {
            if (Holds(path, json))
            {
                if (!Holds(copy, json)) WriteCopy(copy, json, protect);
                return false;
            }
            Directory.CreateDirectory(exeDir);
            // First the old copy goes: whatever stops this half-way, no copy is left that is older than the file.
            File.Delete(copy);
            Write(path, json, replace, protect);
            WriteCopy(copy, json, protect);
        }
        return true;
    }

    private static bool Holds(string path, string json) =>
        File.Exists(path) && string.Equals(File.ReadAllText(path), json, StringComparison.Ordinal);

    private static void WriteCopy(string copy, string json, bool protect)
    {
        try
        {
            Write(copy, json, Replace, protect);
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"OSRA: the pairing is saved, but not its copy; the next look at the file tries again: {ex.Message}");
        }
    }

    private static void Write(string path, string json, Action<string, string> replace, bool protect)
    {
        var temp = path + ".tmp";
        try
        {
            // Protected from its first byte on: the move below keeps the new file's permissions, not the old file's.
            File.Delete(temp);
            using (var stream = protect
                ? new FileInfo(temp).Create(FileMode.CreateNew, FileSystemRights.FullControl, FileShare.None, 4096, FileOptions.None, OnlyTheService())
                : new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                using var writer = new StreamWriter(stream, new System.Text.UTF8Encoding(false));
                writer.Write(json);
                writer.Flush();
                stream.Flush(flushToDisk: true);
            }
            replace(temp, path);
        }
        finally
        {
            if (File.Exists(temp)) File.Delete(temp);
        }
    }

    private static void TryPersistMigratedPin(AgentConfig config, string exeDir)
    {
        try
        {
            config.Save(exeDir);
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(
                $"OSRA: could not persist the parent PIN hash to {Path.Combine(exeDir, FileName)}: {ex.Message}");
        }
    }
}
