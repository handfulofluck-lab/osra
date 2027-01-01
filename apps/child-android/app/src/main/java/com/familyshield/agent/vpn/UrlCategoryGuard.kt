package com.familyshield.agent.vpn

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.BlocklistStore
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.enforcement.AlertKeys
import com.familyshield.agent.enforcement.AttemptCounter
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto
import dagger.hilt.android.qualifiers.ApplicationContext
import java.util.concurrent.ConcurrentHashMap
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Flip4, 11 Dec: enforces the pack's `paths` rules on the page the browser shows. Reddit opened in Chrome loaded
 * an LGBT subreddit while the DNS filter, which only sees `reddit.com`, let it through, and no alert reached the
 * parent. [UrlCategoryPolicy] decides; this class reports the attempt the way [FilterVpnService] reports a blocked
 * site (`web_threat`, one grouped row per host per UTC day, host only while site names are on, never the path) and
 * tells the accessibility service what to do with the page.
 */
@Singleton
class UrlCategoryGuard @Inject constructor(
    @ApplicationContext private val context: Context,
    private val blocklist: BlocklistStore,
    private val rules: RuleRepository,
    private val settings: AgentSettings,
    private val api: ApiService,
    private val consent: ConsentState,
    private val helplineReporter: HelplineAlertReporter,
) {
    enum class Action { NONE, BACK, HOME }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val lastSiteAlert = ConcurrentHashMap<String, Long>()
    @Volatile private var lastBlockedRule: String? = null
    @Volatile private var lastBlockedAtMs: Long = 0L

    /** Called with the address-bar text of the browser in front. */
    fun check(address: String?, nowMs: Long = System.currentTimeMillis()): Action {
        // ADR-0008 §3: enforcement and collection pause together.
        if (consent.isPaused()) return Action.NONE
        // #1811: Precedence 0 — alert-only helplines (domain or host/path) are never blocked;
        // report once per service per UTC day (zero path uploaded) and leave the page open.
        HelplinePolicy.matchAddress(address, blocklist.helplineDomains(), blocklist.helplinePaths())?.let { serviceId ->
            helplineReporter.report(serviceId)
            return Action.NONE
        }
        val allowed = rules.cachedRules()?.webFilter?.allowedDomains.orEmpty()
        val match = UrlCategoryPolicy.match(address, blocklist.paths(), allowed) ?: return Action.NONE
        report(match, nowMs)
        return escalation(lastBlockedRule, lastBlockedAtMs, match.rule, nowMs).also {
            lastBlockedRule = match.rule
            lastBlockedAtMs = nowMs
        }
    }

    private fun report(match: UrlCategoryPolicy.Match, nowMs: Long) {
        val name = DnsFilterPolicy.normalize(match.host)
        if (name.isEmpty() || SiteVisitGate.isExcludedHost(name)) return
        val siteNames = rules.siteNamesEnabled()
        val alertKey = if (siteNames) name else "blocked-day"
        if (!AlertKeys.siteAlertDue(lastSiteAlert[alertKey], nowMs, SITE_ALERT_QUIET_MS)) return
        lastSiteAlert[alertKey] = nowMs
        val reason = "category:${match.category}"
        val day = java.time.LocalDate.now(java.time.ZoneOffset.UTC).toString()
        val attempts = AttemptCounter.next(context, "web", alertKey, day)
        val period = settings.consentPeriodSync()
        scope.launch {
            runCatching {
                api.postInternalAlert(
                    AlertDto(
                        childId = settings.childId(),
                        deviceId = settings.deviceId(),
                        severity = "info",
                        category = "web_threat",
                        // Same words as the DNS filter: with site names off both land in one grouped alert.
                        title = "Blocked site",
                        body = "This device tried to connect to a blocked site, and OSRA stopped it. " +
                            "This can happen in the background, even if nobody opened the page.",
                        // Same shape as the DNS path (#841 finding 5): the host only while site names are on,
                        // the coarse reason otherwise, and never the page path.
                        metadata = if (siteNames) {
                            mapOf("domain" to name, "reason" to reason)
                        } else {
                            mapOf("reason" to "category")
                        },
                        dedupeKey = if (siteNames) AlertKeys.blockedSite(name, day) else "web:$day",
                        attemptCount = attempts,
                        consentPeriod = period,
                    ),
                )
            }
        }
    }

    companion object {
        /** One `web_threat` per host per ten minutes, as in [FilterVpnService]. */
        const val SITE_ALERT_QUIET_MS: Long = 10 * 60 * 1000L

        /** A blocked page still in front this soon after Back is left with Home instead. */
        const val BACK_RETRY_WINDOW_MS: Long = 5_000L

        /**
         * Back leaves the page (or closes a tab opened on it). If the same rule is still in front within
         * [BACK_RETRY_WINDOW_MS], Back did not leave it (a redirect, or the tab's first page), so go Home.
         */
        fun escalation(lastRule: String?, lastAtMs: Long, rule: String, nowMs: Long): Action =
            if (lastRule == rule && nowMs - lastAtMs in 0..BACK_RETRY_WINDOW_MS) Action.HOME else Action.BACK
    }
}
