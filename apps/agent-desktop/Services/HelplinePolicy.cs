using System.Collections.Concurrent;
using System.Globalization;

namespace FamilyShield.Agent.Services;

/// <summary>
/// #1811: Pure matcher for alert-only helplines on Windows (domains + whole-segment `host/path`
/// prefixes). Outside Pause Internet, helplines stay open over Web Filter blocks and produce
/// at most one `helpline_visit` alert per service per UTC day (zero URL/path uploaded). During
/// Pause Internet (#617 7690918085), helpline websites are blocked with zero helpline alerts.
/// </summary>
public static class HelplinePolicy
{
    public static string NormalizeDomain(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return string.Empty;
        var s = raw.Trim().TrimEnd('.').ToLowerInvariant();
        if (s.StartsWith("*.", StringComparison.Ordinal)) s = s[2..];
        return s == "*" ? string.Empty : s;
    }

    public static string? NormalizePathRule(string? raw)
    {
        var split = SplitUrl(raw);
        if (split is null) return null;
        var (host, path) = split.Value;
        var trimmedPath = path.TrimEnd('/');
        if (host.Length == 0 || trimmedPath.Length == 0 || trimmedPath == "/") return null;
        return host + trimmedPath;
    }

    public static bool DomainMatches(string host, string domain)
    {
        var h = NormalizeDomain(host);
        var d = NormalizeDomain(domain);
        return h.Length > 0 && d.Length > 0 &&
               (h == d || h.EndsWith("." + d, StringComparison.Ordinal));
    }

    public static string? MatchRequest(
        string? host,
        string? url,
        IReadOnlyDictionary<string, string> helplineDomains,
        IReadOnlyDictionary<string, string> helplinePaths)
    {
        var normalizedHost = NormalizeDomain(host);
        var split = SplitUrl(url);
        if (normalizedHost.Length == 0 && split is not null)
        {
            normalizedHost = split.Value.Host;
        }
        if (normalizedHost.Length == 0) return null;

        if (helplinePaths.Count > 0 && split is not null)
        {
            var pageHost = split.Value.Host.Length > 0 ? split.Value.Host : normalizedHost;
            var pagePath = split.Value.Path.TrimEnd('/');
            foreach (var (rule, serviceId) in helplinePaths)
            {
                var slash = rule.IndexOf('/');
                if (slash <= 0) continue;
                var ruleHost = rule[..slash];
                var rulePath = rule[slash..];
                if (!DomainMatches(pageHost, ruleHost)) continue;
                if (pagePath == rulePath || pagePath.StartsWith(rulePath + "/", StringComparison.Ordinal))
                {
                    return serviceId;
                }
            }
        }

        if (helplineDomains.Count > 0)
        {
            foreach (var (domain, serviceId) in helplineDomains)
            {
                if (DomainMatches(normalizedHost, domain)) return serviceId;
            }
        }

        return null;
    }

    internal static string FormatUtcDay(DateTime utcNow) =>
        utcNow.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

    public static string DedupeKey(string serviceId, DateTime utcNow) =>
        $"helpline:{serviceId.Trim().ToLowerInvariant()}:{FormatUtcDay(utcNow)}";

    private static (string Host, string Path)? SplitUrl(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var s = raw.Trim().ToLowerInvariant();
        if (s.Any(char.IsWhiteSpace)) return null;
        var hash = s.IndexOf('#');
        if (hash >= 0) s = s[..hash];
        var query = s.IndexOf('?');
        if (query >= 0) s = s[..query];
        var scheme = s.IndexOf("://", StringComparison.Ordinal);
        if (scheme >= 0) s = s[(scheme + 3)..];
        var slash = s.IndexOf('/');
        var host = slash >= 0 ? s[..slash] : s;
        var path = slash >= 0 ? s[slash..] : string.Empty;
        var at = host.LastIndexOf('@');
        if (at >= 0) host = host[(at + 1)..];
        var colon = host.IndexOf(':');
        if (colon >= 0) host = host[..colon];
        host = NormalizeDomain(host);
        return host.Length > 0 ? (host, path) : null;
    }
}

/// <summary>
/// #1827: Per-service per-UTC-day helpline alert tracker for Windows. Uses a single atomic
/// per-key state machine (`StateInFlight` → `StateSent` in place on success; removed only if
/// still `StateInFlight` on failure/exception) so concurrent requests cannot race between a
/// sent-map check and an in-flight claim while transient failures still retry on the next visit.
/// </summary>
public sealed class HelplineAlertTracker
{
    private const byte StateInFlight = 0;
    private const byte StateSent = 1;

    private readonly ConcurrentDictionary<string, byte> _stateByDay = new(StringComparer.Ordinal);

    public async Task<bool> TrySendOnceAsync(
        string serviceId,
        DateTime utcNow,
        Func<string, Task<bool>> postAsync)
    {
        var normalized = serviceId.Trim().ToLowerInvariant();
        if (normalized.Length == 0) return false;
        var key = HelplinePolicy.DedupeKey(normalized, utcNow);
        // Single atomic claim: rejects both already-in-flight and already-sent keys with zero
        // check-then-act window (Codex #1832 7666757082).
        if (!_stateByDay.TryAdd(key, StateInFlight)) return false;

        var ok = false;
        try
        {
            ok = await postAsync(key).ConfigureAwait(false);
            return ok;
        }
        catch
        {
            return false;
        }
        finally
        {
            if (ok)
            {
                _stateByDay[key] = StateSent;
                PruneOldDays(utcNow);
            }
            else
            {
                _stateByDay.TryRemove(new KeyValuePair<string, byte>(key, StateInFlight));
            }
        }
    }

    private void PruneOldDays(DateTime utcNow)
    {
        if (_stateByDay.Count <= 256) return;
        // Prune ONLY completed (`StateSent`) keys whose UTC date (`yyyy-MM-dd`) is strictly
        // older than `utcNow`, so an older request finishing after UTC midnight can never
        // clear a newer day's completed keys and in-flight keys are never evicted (Codex #1832 7667138035).
        var cutoffDate = HelplinePolicy.FormatUtcDay(utcNow);
        foreach (var kvp in _stateByDay)
        {
            if (kvp.Value != StateSent) continue;
            var sep = kvp.Key.LastIndexOf(':');
            if (sep < 0 || sep + 1 >= kvp.Key.Length) continue;
            var keyDate = kvp.Key.AsSpan(sep + 1);
            if (keyDate.CompareTo(cutoffDate.AsSpan(), StringComparison.Ordinal) < 0)
            {
                _stateByDay.TryRemove(kvp);
            }
        }
    }
}
