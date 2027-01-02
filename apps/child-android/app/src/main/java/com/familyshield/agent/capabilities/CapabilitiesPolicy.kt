package com.familyshield.agent.capabilities

import com.familyshield.agent.commands.CommandOutcome
import com.familyshield.agent.network.ClientHeader
import com.familyshield.agent.security.EnforceabilityPolicy
import com.familyshield.agent.security.ProfilePolicy

/**
 * ADR-0034 decision 1: what this phone can actually do, as the report the server stores.
 *
 * **Computed here, never derived on the server** — the agent is the only thing that knows whether the lock
 * screen can show on *this* phone, and the server repeats the verdict (A1). Two consequences shape this file:
 *
 * - a feature is `ready` only when the path that makes it work is **running**, not merely granted: the lock
 *   needs the accessibility service to re-raise the screen, which `EnforceabilityPolicy` already decides;
 * - a build that cannot do a feature at all **omits the key** rather than reporting `not_supported`.
 *   `not_supported` is the server's word, from its static table, and a device that claimed it outside its own
 *   row would be shown as `unavailable` — so the Play artefact says nothing about notifications or the
 *   call/sms log instead of saying something false.
 *
 * Pure and Android-free: [CapabilityFacts] carries primitives, the reporter gathers them, and every rule here
 * is a JVM row.
 */
object CapabilitiesPolicy {

    /** The server's `GRANT_KEYS`, in its order, with the wire name of each. */
    val GRANT_WIRE = listOf(
        "accessibility",
        "usage_access",
        "overlay",
        "device_admin",
        "web_filter",
        "location",
        "private_dns",
        "battery",
        "usb_debugging",
        "notification_listener",
        "install_updates",
        // `full_screen_intent` is iOS/desktop vocabulary and Android has no row for it on this build.
    )

    /** The two features the Play artefact cannot do at all, so it reports neither. */
    val FULL_ONLY_FEATURES = listOf("notification_scan", "call_sms_log")

    const val FEATURE_RESET_PIN = "reset_pin"

    /** ADR-0039 D1: wire key reporting whether another OSRA Kids edition is installed on this phone. */
    const val KEY_DUPLICATE_AGENT = "duplicateAgent"

    const val GRANTED = "granted"
    const val MISSING = "missing"
    const val CONFIRMED_UNVERIFIED = "confirmed_unverified"
    const val NOT_APPLICABLE = "not_applicable"

    /** Issue #1236: separate Xiaomi background pop-up grant key so parent-confirmed unread states stay visible. */
    const val GRANT_MIUI_POPUP = "miui_popup"

    const val READY = "ready"
    const val DEGRADED = "degraded"
    const val UNAVAILABLE = "unavailable"

    /**
     * Everything the report needs, as primitives — what the reporter sees on the phone.
     *
     * [applicableGrants] is the build's list, not the OS's: the Play artefact never asks for notification
     * access (ADR-0016 §4), so for it that key is `not_applicable` rather than `missing`.
     */
    data class CapabilityFacts(
        val versionName: String?,
        val versionCode: Int,
        /** `BuildConfig.CAPTURE_CALL_SMS` — the Full artefact. */
        val fullBuild: Boolean,
        val applicableGrants: Set<String>,
        val grantedGrants: Set<String>,
        val accessibilityRunning: Boolean,
        val canOverlay: Boolean,
        val adminLocked: Boolean,
        val webFilterSetUp: Boolean,
        val tunnelRunning: Boolean,
        val backgroundLocation: Boolean,
        val callSmsGranted: Boolean,
        /** osra-security#6 item 2, or null when the reader could not be asked. */
        val profiles: ProfilePolicy.Report?,
        val installUpdates: Boolean? = null,
        val updateStale: Boolean = false,
        /** #1646: verified ready Full build code (`versionCode`) newer than [versionCode], if any. */
        val pendingUpdateBuild: Long? = null,
        /** #1646: epoch ms when [pendingUpdateBuild] was first accepted on this device. */
        val pendingUpdateDetectedAtMs: Long? = null,
        val update: com.familyshield.agent.update.UpdateProgressReport? = null,
        /**
         * Issue #1079, Claude's fail-visible ruling: what the filter can promise, from
         * [com.familyshield.agent.vpn.DnsFilterPolicy.enforcement]. The parent must never be told a category is
         * blocked while no list enforces it — on child 2 that silence is exactly what happened.
         */
        val webFilter: com.familyshield.agent.vpn.DnsFilterPolicy.EnforcementState =
            com.familyshield.agent.vpn.DnsFilterPolicy.EnforcementState.NOT_APPLICABLE,
        /** Issue #1236: optional `grants.miui_popup` wire state (`granted` / `missing` / `confirmed_unverified` / `not_applicable`). */
        val miuiPopupState: String? = null,
        /** #1108: the encrypted store opens, so a PIN reset from the parent app can be kept. */
        val pinStoreWritable: Boolean = false,
        /** ADR-0039 D1: whether another OSRA Kids edition is installed on this phone; null when unreadable. */
        val duplicateAgent: Boolean? = null,
    )

    /**
     * The report, or null when this build cannot name itself — a report with no `client` block fails the
     * server's strict schema, and a wrong build number is worse than no report (see [ClientHeader.value]).
     *
     * The client block is built from the same normaliser the header uses, so `X-OSRA-Client` and
     * `capabilities.client` can never disagree about which build a phone is running.
     */
    fun report(
        versionName: String?,
        versionCode: Int,
        flavour: String,
        facts: CapabilityFacts,
    ): Map<String, Any?>? {
        if (ClientHeader.value(versionName, versionCode, flavour) == null) return null
        val out = LinkedHashMap<String, Any?>()
        out["client"] = linkedMapOf(
            "app" to ClientHeader.APP,
            "version" to ClientHeader.version(versionName),
            "build" to versionCode,
            "flavour" to flavour,
        )
        out["grants"] = grants(facts)
        out["features"] = features(facts)
        if (facts.fullBuild && facts.updateStale) out["updateStatus"] = "update_stale"
        if (facts.fullBuild) {
            val ready = facts.pendingUpdateBuild
            if (ready != null && ready > versionCode.toLong()) {
                val pending = LinkedHashMap<String, Any>()
                pending["currentBuild"] = versionCode
                pending["readyBuild"] = ready
                facts.pendingUpdateDetectedAtMs?.takeIf { it > 0L }?.let { ms ->
                    pending["detectedAt"] = java.time.Instant.ofEpochMilli(ms).toString()
                }
                out["pendingUpdate"] = pending
            }
        }
        facts.update?.let { update ->
            if (facts.fullBuild) {
                out["update"] = linkedMapOf(
                    "channel" to update.channel,
                    "lastCheckAt" to update.lastCheckAt,
                    "lastResult" to update.lastResult,
                    "failureCode" to update.failureCode,
                )
            }
        }
        facts.profiles?.let { out["profiles"] = mapOf("others" to it.others, "kinds" to it.kinds) }
        facts.duplicateAgent?.let { out[KEY_DUPLICATE_AGENT] = it }
        return out
    }

    /** The grants this build on this phone can have. ADR-0098: a phone may have no battery switch for OSRA. */
    fun applicableGrants(fullBuild: Boolean, batterySwitchAvailable: Boolean): Set<String> =
        GRANT_WIRE.filterTo(LinkedHashSet()) {
            when (it) {
                "notification_listener" -> fullBuild
                "battery" -> batterySwitchAvailable
                else -> true
            }
        }

    /**
     * #1108 / ADR-0039 D1: the report as a pairing claim may carry it. An API older than `reset_pin` or
     * `duplicateAgent` rejects the whole claim over a key it does not know, so those keys stay out and the
     * first regular report adds them. The caller must send and fingerprint this same map: a fingerprint that
     * included either key would suppress that first report.
     */
    fun forPairingClaim(report: Map<String, Any?>): Map<String, Any?> = report
        .filterKeys { it != KEY_DUPLICATE_AGENT }
        .mapValues { (key, value) ->
            if (key == "features" && value is Map<*, *>) value.filterKeys { it != FEATURE_RESET_PIN } else value
        }

    /** One state per grant key, in the vocabulary's order. */
    fun grants(facts: CapabilityFacts): Map<String, String> = LinkedHashMap<String, String>().apply {
        for (key in GRANT_WIRE) {
            if (key == "install_updates") continue
            put(
                key,
                when {
                    key !in facts.applicableGrants -> NOT_APPLICABLE
                    key in facts.grantedGrants -> GRANTED
                    else -> MISSING
                },
            )
        }
        facts.miuiPopupState?.let { put(GRANT_MIUI_POPUP, it) }
        if (facts.fullBuild) facts.installUpdates?.let {
            put("install_updates", if (it) GRANTED else MISSING)
        }
    }

    /** One state per feature this build can do, in the vocabulary's order. */
    fun features(facts: CapabilityFacts): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        out["lock_screen"] = applied(
            EnforceabilityPolicy.lockOutcome(facts.canOverlay, facts.accessibilityRunning, facts.adminLocked),
        )
        // Blocking a launch is the accessibility service's job and nothing else's.
        out["app_blocking"] = if (facts.accessibilityRunning) READY else UNAVAILABLE
        out["screen_time"] = if (GRANTED == grantedState(facts, "usage_access")) READY else UNAVAILABLE
        // **No weaker path exists for the filter**, so a tunnel that is down is `unavailable`, not `degraded`:
        // traffic is not filtered at all, and `pauseInternetOutcome` refuses on the same facts (#535 review, f7).
        // Only the consent and a working tunnel are `ready`.
        out["web_filter"] = when {
            grantedState(facts, "web_filter") != GRANTED -> UNAVAILABLE
            !facts.webFilterSetUp || !facts.tunnelRunning -> UNAVAILABLE
            // #1079: the tunnel is up but the list that blocks the parent's categories is not on the device.
            // Some of the filter still works — SafeSearch and the YouTube rewrite need no pack — so this is
            // `degraded`, not `unavailable`, and the server never refuses a command on `degraded`.
            facts.webFilter == com.familyshield.agent.vpn.DnsFilterPolicy.EnforcementState.UNPROTECTED -> DEGRADED
            else -> READY
        }
        // `pause_internet` is deliberately **weaker** than `web_filter`'s verdict on identical facts: the
        // dispatcher starts the tunnel and waits for it before deciding (`CommandDispatcher`), so a pause asked
        // on a phone with consent but no tunnel is usually carried out. `degraded` is never refused by the
        // server; saying `unavailable` here would refuse a command the phone would have honoured (#535 review,
        // decision F-B).
        out["pause_internet"] = when {
            !facts.webFilterSetUp -> UNAVAILABLE
            facts.tunnelRunning -> READY
            else -> DEGRADED
        }
        // Foreground-only location is a weaker path the agent still serves, so it is degraded rather than
        // unavailable: a `locate_now` works while the app is in the foreground.
        out["location"] = when {
            grantedState(facts, "location") != GRANTED -> UNAVAILABLE
            facts.backgroundLocation -> READY
            else -> DEGRADED
        }
        // Removing the agent needs the admin to hold the uninstall screen, and the service to re-open it.
        out["uninstall_guard"] =
            if (grantedState(facts, "device_admin") == GRANTED && facts.accessibilityRunning) READY else UNAVAILABLE
        // #1108: both editions can take a PIN reset; what can stop it is a Keystore that will not hold a secret.
        // The server queues a reset only on a fresh `ready`, never on silence.
        out[FEATURE_RESET_PIN] = if (facts.pinStoreWritable) READY else UNAVAILABLE
        if (facts.fullBuild) {
            out["notification_scan"] =
                if (grantedState(facts, "notification_listener") == GRANTED) READY else UNAVAILABLE
            out["call_sms_log"] = if (facts.callSmsGranted) READY else UNAVAILABLE
        }
        return out
    }

    private fun grantedState(facts: CapabilityFacts, key: String): String =
        if (key in facts.grantedGrants && key in facts.applicableGrants) GRANTED else MISSING

    private fun applied(outcome: CommandOutcome): String =
        if (outcome is CommandOutcome.Applied) READY else UNAVAILABLE
}
