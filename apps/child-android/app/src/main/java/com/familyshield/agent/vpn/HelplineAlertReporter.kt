package com.familyshield.agent.vpn

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RowOwner
import com.familyshield.agent.data.WaitingClock
import com.familyshield.agent.telemetry.CapturedAt
import dagger.hilt.android.qualifiers.ApplicationContext
import java.time.LocalDate
import java.time.ZoneOffset
import java.util.concurrent.ConcurrentHashMap
import javax.inject.Inject
import javax.inject.Singleton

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

/** One visit to a help service that the parent is still to be told about: never the address, only the service. */
internal data class HelplineVisit(
    val serviceId: String,
    val utcDay: String,
    val owner: RowOwner,
    val at: CapturedAt,
    /** On the [WaitingClock], for ADR-0094's limit only. */
    val readAt: Long,
)

/**
 * #1811: Raises one `helpline_visit` warning alert per helpline service per UTC day.
 * Carries only `serviceId` (never the raw URL or page path); the server resolves the
 * trusted display name from `pack.json` and enforces the same per-service-per-day dedupe key.
 *
 * [HelplineAlertWorker] sends it, so an alert raised while the phone is offline waits instead of being lost.
 */
@Singleton
class HelplineAlertReporter internal constructor(
    private val settings: AgentSettings,
    private val consent: ConsentState,
    private val clock: () -> CapturedAt,
    private val waitingClock: () -> Long,
    private val send: (HelplineVisit) -> Unit,
) {
    @Inject constructor(@ApplicationContext context: Context, settings: AgentSettings, consent: ConsentState) :
        this(settings, consent, { CapturedAt.now(context) }, { WaitingClock.get(context).now() }, { HelplineAlertWorker.enqueue(context, it) })

    private val raised = ConcurrentHashMap<Pair<String, RowOwner>, Boolean>()

    fun report(serviceId: String, utcDay: String = LocalDate.now(ZoneOffset.UTC).toString()) {
        if (consent.isPaused()) return
        val normalized = serviceId.trim().lowercase()
        if (normalized.isEmpty()) return
        val owner = settings.ownerForNewRowSync() ?: return
        // A visit in the next settings period is one of its own: the alert of the period before may be refused.
        val key = HelplinePolicy.dedupeKey(normalized, utcDay) to owner
        if (raised.putIfAbsent(key, true) != null) return
        if (raised.size > 256) raised.keys.removeIf { !it.first.endsWith(":$utcDay") }
        send(HelplineVisit(normalized, utcDay, owner, clock(), waitingClock()))
    }
}
