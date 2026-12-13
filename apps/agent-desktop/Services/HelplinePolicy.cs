using System.Collections.Concurrent;

namespace FamilyShield.Agent.Services;

/// <summary>
/// #1811: Pure matcher for alert-only helplines on Windows (domains + whole-segment `host/path`
/// prefixes). Helplines are never blocked — even under Web Filter or Pause Internet — and produce
/// at most one `helpline_visit` alert per service per UTC day (zero URL/path uploaded).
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

    public static string DedupeKey(string serviceId, DateTime utcNow) =>
        $"helpline:{serviceId.Trim().ToLowerInvariant()}:{utcNow:yyyy-MM-dd}";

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
/// #1827: Per-service per-UTC-day helpline alert tracker for Windows. Marks a day's dedupe key as
/// sent ONLY after the API POST succeeds (`true`), so a transient network failure retries on the
/// next visit while concurrent requests for the same service coalesce via `_inFlight`.
/// </summary>
public sealed class HelplineAlertTracker
{
    private readonly ConcurrentDictionary<string, byte> _sentByDay = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, byte> _inFlight = new(StringComparer.Ordinal);

    public async Task<bool> TrySendOnceAsync(
        string serviceId,
        DateTime utcNow,
        Func<string, Task<bool>> postAsync)
    {
        var normalized = serviceId.Trim().ToLowerInvariant();
        if (normalized.Length == 0) return false;
        var key = HelplinePolicy.DedupeKey(normalized, utcNow);
        if (_sentByDay.ContainsKey(key)) return false;
        if (!_inFlight.TryAdd(key, 0)) return false;

        try
        {
            var ok = await postAsync(key).ConfigureAwait(false);
            if (ok)
            {
                _sentByDay.TryAdd(key, 0);
                PruneOldDays(utcNow);
            }
            return ok;
        }
        catch
        {
            return false;
        }
        finally
        {
            _inFlight.TryRemove(key, out _);
        }
    }

    private void PruneOldDays(DateTime utcNow)
    {
        if (_sentByDay.Count <= 256) return;
        var suffix = $":{utcNow:yyyy-MM-dd}";
        foreach (var existing in _sentByDay.Keys)
        {
            if (!existing.EndsWith(suffix, StringComparison.Ordinal))
            {
                _sentByDay.TryRemove(existing, out _);
            }
        }
    }
}
