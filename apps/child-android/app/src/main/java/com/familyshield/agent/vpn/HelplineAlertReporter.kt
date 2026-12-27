package com.familyshield.agent.vpn

import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.concurrent.ConcurrentHashMap
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * #1811: Pure JVM matcher for alert-only helplines (domains + `host/path` prefixes via [UrlCategoryPolicy]).
 * Never returns a block action; returns only the matched helpline `serviceId` so the caller can leave the
 * site open and raise one deduped `helpline_visit` alert per service per UTC day.
 */
object HelplinePolicy {

    /** Matches a DNS query host against `domain -> serviceId` using DNS label suffix boundaries. */
    fun matchDomain(host: String?, helplineDomains: Map<String, String>): String? {
        if (helplineDomains.isEmpty()) return null
        val name = DnsFilterPolicy.normalize(host ?: return null)
        if (name.isEmpty()) return null
        return helplineDomains.entries.firstOrNull { DnsFilterPolicy.matches(name, it.key) }?.value
    }

    /**
     * Matches a browser address-bar string against both `helplinePaths` (`host/path` via [UrlCategoryPolicy],
     * ignoring parent `allowedDomains`) and `helplineDomains`. Paths are checked first so a page-scoped
     * helpline on a general host (e.g. `reddit.com/r/suicidewatch`) matches cleanly.
     */
    fun matchAddress(
        address: String?,
        helplineDomains: Map<String, String>,
        helplinePaths: Map<String, String>,
    ): String? {
        if (address.isNullOrBlank()) return null
        if (helplinePaths.isNotEmpty()) {
            UrlCategoryPolicy.match(address, helplinePaths, allowedDomains = emptyList())?.let {
                return it.category // map value is the helpline serviceId
            }
        }
        if (helplineDomains.isNotEmpty()) {
            val host = extractHost(address) ?: return null
            return matchDomain(host, helplineDomains)
        }
        return null
    }

    /**
     * #1827: Outcome of a forwarded DNS query in [FilterVpnService].
     * - Helpline visits NEVER enter browsing history (`recordSiteVisit = false`, matching Windows).
     * - Under Pause Internet or sinkhole-all mode, traffic is dropped, so a DNS lookup alone must
     *   NOT raise `"This service always stays open."` (`reportHelplineAlert = false`).
     */
    data class VpnForwardOutcome(
        val reportHelplineAlert: Boolean,
        val recordSiteVisit: Boolean,
    )

    fun vpnForwardOutcome(
        decision: DnsFilterPolicy.Decision,
        pausedInternet: Boolean,
        sinkholeAll: Boolean = false,
    ): VpnForwardOutcome {
        val isHelpline =
            decision.action == DnsFilterPolicy.Action.FORWARD && decision.reason == "helpline"
        return VpnForwardOutcome(
            reportHelplineAlert = isHelpline && !pausedInternet && !sinkholeAll,
            recordSiteVisit = !isHelpline,
        )
    }

    fun dedupeKey(serviceId: String, utcDay: String): String =
        "helpline:${serviceId.trim().lowercase()}:$utcDay"

    private fun extractHost(raw: String): String? {
        var s = raw.trim().lowercase()
        if (s.isEmpty() || s.any { it.isWhitespace() }) return null
        s = s.substringBefore('#').substringBefore('?')
        val scheme = s.indexOf("://")
        if (scheme >= 0) s = s.substring(scheme + 3)
        val slash = s.indexOf('/')
        val host = (if (slash >= 0) s.substring(0, slash) else s)
            .substringAfterLast('@')
            .substringBefore(':')
            .trimEnd('.')
            .removePrefix("*.")
        return if (host.contains('.')) host else null
    }
}

/**
 * #1811: Posts one `helpline_visit` warning alert per helpline service per UTC day.
 * Carries only `serviceId` (never the raw URL or page path); the server resolves the
 * trusted display name from `pack.json` and enforces the same per-service-per-day dedupe key.
 */
@Singleton
class HelplineAlertReporter @Inject constructor(
    private val settings: AgentSettings,
    private val api: ApiService,
    private val consent: ConsentState,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val sentByDay = ConcurrentHashMap<String, Boolean>()

    fun report(serviceId: String, utcDay: String = LocalDate.now(ZoneOffset.UTC).toString()) {
        if (consent.isPaused()) return
        val normalized = serviceId.trim().lowercase()
        if (normalized.isEmpty()) return
        val key = HelplinePolicy.dedupeKey(normalized, utcDay)
        if (sentByDay.putIfAbsent(key, true) != null) return
        if (sentByDay.size > 256) {
            sentByDay.keys.removeIf { !it.endsWith(":$utcDay") }
        }
        scope.launch {
            runCatching {
                api.postInternalAlert(
                    AlertDto(
                        childId = settings.childId(),
                        deviceId = settings.deviceId(),
                        severity = "warning",
                        category = "helpline_visit",
                        title = "Connection to a help or crisis service",
                        // Not "visited": this is a name lookup, before any page opens.
                        body = "This device tried to connect to a help or crisis service. This can happen in " +
                            "the background, even if nobody opened the page. This service always stays open.",
                        metadata = mapOf("serviceId" to normalized),
                        dedupeKey = key,
                    ),
                )
            }.onFailure {
                // Allow retry on transient network failure within the same day.
                sentByDay.remove(key)
            }
        }
    }
}
