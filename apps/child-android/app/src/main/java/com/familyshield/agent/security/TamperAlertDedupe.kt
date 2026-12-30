package com.familyshield.agent.security

/**
 * Idempotency key for the device-admin-removed alert (issue #225).
 *
 * One deactivation used to page the parent twice: the expedited worker enqueued by
 * [GuardianAdminReceiver.onDisabled] posted, and the 60-s drain in `LocationService` enqueued the
 * same work again when it saw the still-pending flag or the tier drop. The key names the event —
 * device, alert type and the disable timestamp recorded in `onDisabled` — so both paths compute the
 * same value and the second POST is skipped. The server's partial unique index on
 * `(deviceId, category, dedupeKey)` is the backstop when the two workers race.
 */
object TamperAlertDedupe {

    /** The disable timestamp is 0 only for a tier drop observed without `onDisabled`; the drain sets it. */
    fun adminRemovalKey(deviceId: String?, disabledAtMs: Long): String =
        "${deviceId ?: "unknown"}|${TamperAlertWorker.TYPE_ADMIN_REMOVED}|$disabledAtMs"

    /**
     * Issue #227: the identity of one remove-protection **window**, not one attempt. The server
     * updates this row's count when a later attempt in the same window repeats the key; the count is
     * data on the key, so putting it in the key would create a row per attempt again.
     */
    fun guardAggregateKey(deviceId: String?, windowStartMs: Long): String =
        "${deviceId ?: "unknown"}|${TamperAlertWorker.TYPE_GUARD_TRIGGERED}|$windowStartMs"

    /**
     * The client-side "already posted" key for one count inside the window. It includes the count so
     * a higher count posts to the same server row, while a WorkManager retry of the **same** work
     * (lost response) is a no-op. Recorded only after the POST returns, as [TamperAlertDispatcher]
     * requires.
     */
    fun guardPostKey(deviceId: String?, window: GuardAttemptWindow.State): String =
        "${guardAggregateKey(deviceId, window.windowStartMs)}|${window.count}"

    /**
     * osra-security#29, second half: one alert per unbind. The moment the service was unbound is the identity, so
     * turning accessibility off, on and off again is two alerts and a WorkManager retry of one is a no-op.
     */
    fun accessibilityOffKey(deviceId: String?, unboundAtMs: Long): String =
        "${deviceId ?: "unknown"}|${TamperAlertWorker.TYPE_ACCESSIBILITY_OFF}|$unboundAtMs"

    /**
     * #1706: one recovery update per reported accessibility-off episode. Keyed on the off episode's
     * timestamp so retries and duplicate rebinds send at most one "back on" update per off/on pair.
     */
    fun accessibilityRestoredKey(deviceId: String?, offEpisodeAtMs: Long): String =
        "${deviceId ?: "unknown"}|${TamperAlertWorker.TYPE_ACCESSIBILITY_RESTORED}|$offEpisodeAtMs"

    /**
     * Issue #175: one blocked app that stayed visible in picture-in-picture or split screen after the
     * agent's raises. The episode (package + layout + when it began) is the identity, so the parent
     * hears once per episode and a WorkManager retry is a no-op.
     */

    fun blockBypassKey(deviceId: String?, app: String, layout: String, episodeStartMs: Long): String =
        "${deviceId ?: "unknown"}|${TamperAlertWorker.TYPE_BLOCK_BYPASS}|$app|$layout|$episodeStartMs"

    /**
     * #792 (Antigravity B1): one parent alert per lockout. The identity is the failure that opened it and the
     * count at that moment, so a retry of the same work is a no-op and the next lockout is a new row.
     */
    fun pinLockoutKey(deviceId: String?, lastFailureMs: Long, failures: Int): String =
        "${deviceId ?: "unknown"}|${TamperAlertWorker.TYPE_PIN_LOCKOUT}|$lastFailureMs|$failures"

    /**
     * #1305 Item 30 (Ahmed 7298977662): one alert per VPN disconnect/revocation event.
     * Keyed on the event instant so WorkManager retries of the same revocation are no-ops
     * while a later revocation after reconnect produces a new key.
     */
    fun vpnRevokedKey(deviceId: String?, eventAtMs: Long): String =
        "${deviceId ?: "unknown"}|${TamperAlertWorker.TYPE_VPN_REVOKED}|$eventAtMs"

    /**
     * #1305 Item 30 (Ahmed 7298977662): one alert per overlay-permission revocation edge.
     * Keyed on the persisted revocation instant so a lost-response retry 60 s later dedupes
     * on the server, while a later revocation after re-granting overlay starts a new key.
     */
    fun overlayRevokedKey(deviceId: String?, eventAtMs: Long): String =
        "${deviceId ?: "unknown"}|overlay_revoked|$eventAtMs"

    /**
     * #1305 Item 30 (Ahmed 7298977662): one alert per Private DNS bypass alert window.
     * Keyed on the resolved bypass instant so lost-response retries dedupe on the server,
     * while a recovery + re-bypass or next throttle window mints a new key.
     */
    fun privateDnsBypassKey(deviceId: String?, eventAtMs: Long): String =
        "${deviceId ?: "unknown"}|private_dns_bypass|$eventAtMs"

    /**
     * #1305 Item 30 (Ahmed 7298977662): one alert per package update/reinstall.
     * Keyed on PackageManager's `lastUpdateTime` so duplicate broadcasts for the same
     * update dedupe on the server while a subsequent update produces a new key.
     */
    fun packageReplacedKey(deviceId: String?, lastUpdateMs: Long): String =
        "${deviceId ?: "unknown"}|replaced|$lastUpdateMs"

    /**
     * #1438: one critical tamper alert per location-turned-off episode.
     * Keyed on the transition timestamp so simultaneous broadcasts and WorkManager retries
     * dedupe on both client and server while a later off-transition creates a new row.
     */
    fun locationDisabledKey(deviceId: String?, eventAtMs: Long): String =
        "${deviceId ?: "unknown"}|${TamperAlertWorker.TYPE_LOCATION_DISABLED}|$eventAtMs"

    /**
     * #1707: one alert per battery episode. Keyed on the instant the watchdog reported it, so WorkManager
     * retries dedupe on the client and the server while a later episode (after the exemption came back and
     * was lost again) is a new row.
     */
    fun notificationsOffKey(deviceId: String?, eventAtMs: Long): String =
        "${deviceId ?: "unknown"}|${TamperAlertWorker.TYPE_NOTIFICATIONS_OFF}|$eventAtMs"

    fun batteryExemptionLostKey(deviceId: String?, eventAtMs: Long): String =
        "${deviceId ?: "unknown"}|${TamperAlertWorker.TYPE_BATTERY_EXEMPTION_LOST}|$eventAtMs"

    /** The latest instant among [postedKeys] made by [batteryExemptionLostKey] for this device, or `null`. */
    fun batteryExemptionLostInstant(postedKeys: Set<String>, deviceId: String?): Long? {
        val prefix = "${deviceId ?: "unknown"}|${TamperAlertWorker.TYPE_BATTERY_EXEMPTION_LOST}|"
        return postedKeys.filter { it.startsWith(prefix) }.mapNotNull { it.removePrefix(prefix).toLongOrNull() }.maxOrNull()
    }

    /** ADR-0098: one alert for each use of the parent PIN for the battery steps. */
    fun batterySettingOpenedKey(deviceId: String?, eventAtMs: Long): String =
        "${deviceId ?: "unknown"}|${TamperAlertWorker.TYPE_BATTERY_SETTING_OPENED}|$eventAtMs"

    /** One alert each time the exact location is switched off; a repeat of the same time is the same alert. */
    fun preciseLocationOffKey(deviceId: String?, eventAtMs: Long): String =
        "${deviceId ?: "unknown"}|${TamperAlertWorker.TYPE_PRECISE_LOCATION_OFF}|$eventAtMs"

    /**
     * #1438: one recovery alert when location is turned back on after an off episode.
     */
    fun locationRestoredKey(deviceId: String?, eventAtMs: Long): String =
        "${deviceId ?: "unknown"}|${TamperAlertWorker.TYPE_LOCATION_RESTORED}|$eventAtMs"

    /**
     * Resolves the event timestamp for polled tamper checks (`overlay_revoked`, `private_dns_bypass`).
     *
     * Reuses [pendingAtMs] while a prior POST for that incident has not yet succeeded
     * (`pendingAtMs > lastRecordedAlertMs` or never recorded), so a lost HTTP response retries with
     * the exact same dedupe key. Once recorded (or cleared on recovery), a subsequent alert window
     * stamps [nowMs].
     */
    fun resolvePendingEventAtMs(pendingAtMs: Long, lastRecordedAlertMs: Long?, nowMs: Long): Long =
        if (pendingAtMs > 0L && (lastRecordedAlertMs == null || pendingAtMs > lastRecordedAlertMs)) {
            pendingAtMs
        } else {
            nowMs
        }

    /** Masks a device identifier for logcat so raw UUIDs are not written to device logs. */
    fun maskDeviceId(deviceId: String?): String {
        val trimmed = deviceId?.trim().orEmpty()
        if (trimmed.isEmpty()) return "unknown"
        if (trimmed.length <= 4) return "****"
        return "****${trimmed.takeLast(4)}"
    }

    /** Replaces the raw [deviceId] inside [dedupeKey] with its masked suffix for safe logging. */
    fun maskDedupeKey(dedupeKey: String?, deviceId: String?): String {
        if (dedupeKey.isNullOrBlank()) return "none"
        val rawId = deviceId?.trim().orEmpty()
        if (rawId.isNotEmpty() && dedupeKey.contains(rawId)) {
            return dedupeKey.replace(rawId, maskDeviceId(rawId))
        }
        return dedupeKey
    }

    /**
     * #1305 Item 30 (Ahmed 7298977662): formats the expedited worker sent log with masked device IDs
     * and, for aggregated guard alerts, the running attempt count and distinct screens tried.
     */
    fun formatWorkerSentLog(
        type: String,
        dedupeKey: String?,
        deviceId: String?,
        guardWindow: GuardAttemptWindow.State?,
    ): String {
        val masked = maskDedupeKey(dedupeKey, deviceId)
        return if (type == TamperAlertWorker.TYPE_GUARD_TRIGGERED && guardWindow != null) {
            "tamper alert '$type' sent via expedited worker (dedupeKey=$masked, count=${guardWindow.count}, screens=${guardWindow.screens})"
        } else {
            "tamper alert '$type' sent via expedited worker (dedupeKey=$masked)"
        }
    }

    /**
     * #1305 Item 30 (Ahmed 7298977662): formats the immediate direct guard alert fields with a masked
     * device ID alongside the attempt count, screens tried, and detail.
     */
    fun formatDirectGuardSentFields(
        dedupeKey: String?,
        deviceId: String?,
        window: GuardAttemptWindow.State,
        detail: String,
    ): String {
        val masked = maskDedupeKey(dedupeKey, deviceId)
        return "dedupeKey=$masked, count=${window.count}, screens=${window.screens}, detail=$detail"
    }

    /** Full formatted line for immediate direct guard alert logs (uses [formatDirectGuardSentFields]). */
    fun formatDirectGuardSentLog(
        dedupeKey: String?,
        deviceId: String?,
        window: GuardAttemptWindow.State,
        detail: String,
    ): String = "guard tamper alert sent directly (${formatDirectGuardSentFields(dedupeKey, deviceId, window, detail)})"
}

/**
 * Runs [post] at most once per dedupe key. A key already recorded short-circuits before the POST;
 * if [post] throws, the key is not recorded, so the caller's retry still tries again.
 *
 * The rule lives here, free of Android types, because the worker itself cannot run in a JVM test.
 */
class TamperAlertDispatcher(
    private val wasPosted: (String) -> Boolean,
    private val recordPosted: (String) -> Unit,
) {

    /** @return true when [post] ran, false when this key was already posted. */
    /** @return true when [post] ran, false when this key was already posted. */
    suspend fun dispatch(dedupeKey: String?, post: suspend () -> Unit): Boolean {
        if (dedupeKey != null && wasPosted(dedupeKey)) return false
        // The key is recorded only after the POST returns: a failure must leave the retry possible.
        post()
        if (dedupeKey != null) recordPosted(dedupeKey)
        return true
    }
}
