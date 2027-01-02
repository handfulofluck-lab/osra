package com.familyshield.agent.vpn

import android.os.SystemClock
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SuggestiveSiteVisitDto
import java.io.IOException
import java.net.IDN
import java.net.URI
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import retrofit2.HttpException

/** #1817: a foreground page signal only. The server classifies and emits any alert. */
internal class SuggestiveSiteVisitReporter(
    private val api: ApiService,
    private val settings: AgentSettings,
    private val rules: RuleRepository,
    private val consent: ConsentState,
    private val scope: CoroutineScope,
) {
    private val recent = RecentSuggestiveSiteVisits()

    fun observe(address: String?) {
        if (!maySend()) return
        val domain = SuggestiveSiteAddress.domain(address) ?: return
        val deviceId = settings.deviceIdSync() ?: return
        val generation = settings.pairingGenerationSync()
        val consentEpoch = consent.pauseEpoch()
        val period = settings.consentPeriodSync()
        if (!settings.isSignAndUploadAllowedSync() || !recent.record(deviceId, consentEpoch, domain, SystemClock.elapsedRealtime())) return

        scope.launch {
            if (!maySend() || consent.pauseEpoch() != consentEpoch ||
                generation != settings.pairingGenerationSync() || deviceId != settings.deviceIdSync() ||
                !settings.isSignAndUploadAllowedSync()
            ) return@launch
            try {
                api.postSuggestiveSiteVisit(deviceId, SuggestiveSiteVisitDto(domain, period))
            } catch (error: HttpException) {
                if (generation == settings.pairingGenerationSync()) consent.onPollFailure(error)
            } catch (_: IOException) {
                // A later foreground visit can be evaluated. Browsing input is never queued on disk.
            }
        }
    }

    private fun maySend(): Boolean = !consent.isPaused() && rules.suggestiveSiteAlertsEnabled()
}

internal object SuggestiveSiteAddress {
    private val scheme = Regex("^[A-Za-z][A-Za-z0-9+.-]*://")
    private val label = Regex("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")
    private val publicSuffix = Regex("(?:[a-z]{2,63}|xn--[a-z0-9-]+)")
    private val reservedSuffixes = setOf("arpa", "example", "home", "internal", "invalid", "lan", "local", "localhost", "onion", "test")

    fun domain(address: String?): String? {
        val value = address?.trim()?.takeIf { it.isNotEmpty() && it.length <= 8192 } ?: return null
        val uri = runCatching { URI(if (scheme.containsMatchIn(value)) value else "https://$value") }.getOrNull() ?: return null
        if (!uri.scheme.equals("https", ignoreCase = true) && !uri.scheme.equals("http", ignoreCase = true)) return null
        val authority = uri.rawAuthority ?: return null
        if (authority.any { it == '@' || it == '[' || it == ']' || it == '%' }) return null
        if (':' in authority) {
            val port = authority.substringAfter(':').toIntOrNull() ?: return null
            if (port !in 1..65535) return null
        }

        val domain = runCatching {
            IDN.toASCII(authority.substringBefore(':').removeSuffix("."), IDN.USE_STD3_ASCII_RULES).lowercase(Locale.ROOT)
        }.getOrNull() ?: return null
        val labels = domain.split('.')
        if (domain.length > 253 || labels.size < 2 || labels.any { !label.matches(it) }) return null
        val suffix = labels.last()
        if (!publicSuffix.matches(suffix) || suffix in reservedSuffixes) return null
        return domain.takeUnless(SiteVisitGate::isExcludedHost)
    }
}

internal class RecentSuggestiveSiteVisits {
    private val seen = LinkedHashMap<String, Long>(64, 0.75f, true)
    private var deviceAndConsent: Pair<String, Long>? = null

    @Synchronized
    fun record(deviceId: String, consentEpoch: Long, domain: String, now: Long): Boolean {
        val scope = deviceId to consentEpoch
        if (deviceAndConsent != scope) {
            seen.clear()
            deviceAndConsent = scope
        }
        if (seen[domain]?.let { now - it in 0 until VISIT_WINDOW_MS } == true) return false
        seen[domain] = now
        if (seen.size > 64) seen.remove(seen.keys.first())
        return true
    }

    private companion object {
        const val VISIT_WINDOW_MS = 10 * 60 * 1000L
    }
}
