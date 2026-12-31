package com.familyshield.agent.vpn

import com.familyshield.agent.network.dto.RuleSetDto

/**
 * #1051 (way A, lead 8254872026): a blocked site's page that is already in front in a browser — the video stream
 * comes from a shared name the DNS filter deliberately leaves open (`googlevideo.com`) — is covered by the OSRA
 * block page, with the address the app already reads ([com.familyshield.agent.social.SearchCapture] → the
 * `onAddressRead` hook [UrlCategoryGuard] uses). No new permission, no new reading; the path stays on the phone.
 *
 * Pure rules (JVM-tested):
 * - the host of the address-bar text is parsed as in [UrlCategoryPolicy]: lower-cased, scheme, `user@`, port,
 *   path, query and fragment dropped; a text with a space is a search draft, not an address;
 * - the blocked rules are the ones the DNS sink uses for names: the parent's blocked domains plus the ones
 *   derived from a blocked app ([AppDomainBlockPolicy]); an explicitly allowed domain wins ([DnsFilterPolicy]
 *   precedence), so an allowed site stays open, also when its video comes from the same video server;
 * - the longest matching rule names the site (one quiet rule for www./m./youtube.com, as [DnsFilterPolicy]);
 * - retry care as [UrlCategoryGuard]: a repeat of the same rule inside [RETRY_WINDOW_MS] also sends the phone
 *   Home before the block page comes again, so a page that returns at once leaves the browser.
 */
object SiteBlockPolicy {
    const val RETRY_WINDOW_MS: Long = 5_000L

    data class Trigger(val rule: String, val sendHome: Boolean)

    /** The host of an address-bar text: lower-cased, no scheme, `user@`, port, path, query or fragment. */
    fun hostOf(address: String?): String? {
        var s = address?.trim()?.lowercase() ?: return null
        if (s.isEmpty() || s.any { it.isWhitespace() }) return null
        s = s.substringBefore('#').substringBefore('?')
        val scheme = s.indexOf("://")
        if (scheme >= 0) s = s.substring(scheme + 3)
        val slash = s.indexOf('/')
        var host = if (slash >= 0) s.substring(0, slash) else s
        host = host.substringAfterLast('@').substringBefore(':').trimEnd('.').removePrefix("*.")
        return host.takeIf { it.isNotEmpty() && it.contains('.') }
    }

    /** The blocked rule that covers the page's host, or null; an allowed domain wins. */
    fun blockedRuleFor(address: String?, rules: RuleSetDto?): String? {
        val host = hostOf(address) ?: return null
        val wf = rules?.webFilter ?: return null
        val allowed = wf.allowedDomains.map(DnsFilterPolicy::normalize).filter { it.isNotEmpty() }
        if (allowed.any { DnsFilterPolicy.matches(host, it) }) return null
        val blocked = (wf.blockedDomains + AppDomainBlockPolicy.blockedDomains(rules.appRules))
            .map(DnsFilterPolicy::normalize)
            .filter { it.isNotEmpty() && it.contains('.') }
        return blocked.filter { DnsFilterPolicy.matches(host, it) }.maxByOrNull { it.length }
    }

    /** What one address read does, given the rule last handled and when; null = no block page. */
    fun decide(address: String?, rules: RuleSetDto?, lastRule: String?, lastAtMs: Long, nowMs: Long): Trigger? {
        val rule = blockedRuleFor(address, rules) ?: return null
        val sendHome = rule == lastRule && nowMs - lastAtMs in 0..RETRY_WINDOW_MS
        return Trigger(rule, sendHome)
    }

    /** The block page may come to the front only when none of SOS, a Ring or a Lock is active or showing. */
    fun mayCoverPage(lockActive: Boolean, ringing: Boolean, sosShowing: Boolean): Boolean =
        !lockActive && !ringing && !sosShowing
}
