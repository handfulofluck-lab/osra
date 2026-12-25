package com.familyshield.agent.vpn

/**
 * Flip4, 11 Dec: the DNS filter ([DnsFilterPolicy]) sees names, not pages, so it cannot tell `reddit.com/r/lgbt`
 * from the rest of Reddit. The blocklist pack's `paths` entries (`host/path` prefixes) are matched here against
 * the page address the browser shows in its address bar, which [com.familyshield.agent.social.SearchCapture]
 * already reads for every listed browser.
 *
 * Pure, so every row is a JVM test. Matching rules:
 * - the address is lower-cased; scheme, `user@`, port, query and fragment are dropped;
 * - a rule host matches itself and any subdomain (`reddit.com` covers `www.`, `old.`, `m.`, `new.reddit.com`),
 *   never a look-alike (`notreddit.com`);
 * - a rule path matches whole segments: `/r/gay` covers `/r/gay` and `/r/gay/comments/…`, never `/r/gaming`;
 * - an explicitly allowed domain (or a subdomain of one) wins, exactly as it does in [DnsFilterPolicy].
 *
 * The page path is used only for this decision on the phone; it is never uploaded (#830: activity and alerts
 * carry a host at most).
 */
object UrlCategoryPolicy {

    data class Match(val host: String, val category: String, val rule: String)

    /** A pack entry as a `host/path` key with no trailing slash, or null when it has no host or no path. */
    fun normalizeRule(raw: String?): String? {
        val parts = split(raw) ?: return null
        val (host, path) = parts
        if (host.isEmpty() || path.isEmpty() || path == "/") return null
        return host + path.trimEnd('/')
    }

    /**
     * The blocked category for the page in [address], or null. [rules] is the store's `host/path` -> category
     * map (already filtered to the family's blocked categories); [allowedDomains] is the parent's allow list.
     */
    fun match(address: String?, rules: Map<String, String>, allowedDomains: Collection<String> = emptyList()): Match? {
        if (rules.isEmpty()) return null
        val (host, path) = split(address) ?: return null
        if (host.isEmpty() || !host.contains('.')) return null
        if (allowedDomains.any { hostCovers(DnsFilterPolicy.normalize(it), host) }) return null
        val pagePath = path.trimEnd('/')
        for ((rule, category) in rules) {
            val slash = rule.indexOf('/')
            if (slash <= 0) continue
            val ruleHost = rule.substring(0, slash)
            val rulePath = rule.substring(slash)
            if (!hostCovers(ruleHost, host)) continue
            if (pagePath == rulePath || pagePath.startsWith("$rulePath/")) return Match(host, category, rule)
        }
        return null
    }

    private fun hostCovers(ruleHost: String, host: String): Boolean =
        ruleHost.isNotEmpty() && (host == ruleHost || host.endsWith(".$ruleHost"))

    /** (host, path) from an address-bar text or a pack rule; path starts with `/` or is empty. */
    private fun split(raw: String?): Pair<String, String>? {
        var s = raw?.trim()?.lowercase() ?: return null
        if (s.isEmpty() || s.any { it.isWhitespace() }) return null // a search draft, not an address
        s = s.substringBefore('#').substringBefore('?')
        val scheme = s.indexOf("://")
        if (scheme >= 0) s = s.substring(scheme + 3)
        val slash = s.indexOf('/')
        var host = if (slash >= 0) s.substring(0, slash) else s
        val path = if (slash >= 0) s.substring(slash) else ""
        host = host.substringAfterLast('@').substringBefore(':').trimEnd('.').removePrefix("*.")
        return host to path
    }
}
