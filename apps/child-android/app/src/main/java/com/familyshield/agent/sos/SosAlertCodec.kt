package com.familyshield.agent.sos

import com.familyshield.agent.network.dto.AlertDto

/**
 * #1507: the SOS alert as flat key/value pairs, so [SosRetryWorker] can carry the exact AlertDto the tap built
 * (same dedupeKey, same title, same location keys) in WorkManager's persisted input data.
 *
 * Pure and JVM-tested; the worker wraps the map in `workDataOf` and unwraps `Data.keyValueMap`.
 */
object SosAlertCodec {

    internal const val KEY_CHILD_ID = "sos.childId"
    internal const val KEY_DEVICE_ID = "sos.deviceId"
    internal const val KEY_SEVERITY = "sos.severity"
    internal const val KEY_CATEGORY = "sos.category"
    internal const val KEY_TITLE = "sos.title"
    internal const val KEY_BODY = "sos.body"
    internal const val KEY_DEDUPE = "sos.dedupeKey"
    internal const val KEY_TAPPED_AT_MS = "sos.tappedAtMs"
    internal const val KEY_TAP_ELAPSED_MS = "sos.tapElapsedMs"
    internal const val KEY_TAP_BOOT_COUNT = "sos.tapBootCount"
    internal const val KEY_RETRY_INDEX = "sos.retryIndex"
    internal const val METADATA_PREFIX = "sos.m."

    /**
     * One queued SOS: the alert, when the child tapped, how many persistent retries already failed, and the tap on
     * the clock since the start of the phone (null when unknown, and for an SOS queued by an older version).
     */
    data class Queued(val alert: AlertDto, val tappedAtMs: Long, val retryIndex: Int, val tap: SosTap? = null)

    fun encode(queued: Queued): Map<String, Any> {
        val a = queued.alert
        val out = LinkedHashMap<String, Any>()
        a.childId?.let { out[KEY_CHILD_ID] = it }
        a.deviceId?.let { out[KEY_DEVICE_ID] = it }
        out[KEY_SEVERITY] = a.severity
        out[KEY_CATEGORY] = a.category
        out[KEY_TITLE] = a.title
        out[KEY_BODY] = a.body
        a.dedupeKey?.let { out[KEY_DEDUPE] = it }
        out[KEY_TAPPED_AT_MS] = queued.tappedAtMs
        out[KEY_RETRY_INDEX] = queued.retryIndex
        queued.tap?.let {
            out[KEY_TAP_ELAPSED_MS] = it.elapsedMs
            out[KEY_TAP_BOOT_COUNT] = it.bootCount
        }
        for ((k, v) in a.metadata) out[METADATA_PREFIX + k] = v
        return out
    }

    /**
     * Null when the input is not a queued SOS (missing category, title, dedupe key or tap time): the worker then
     * ends rather than post a half-built alert. A queued SOS always has a dedupe key, so a repeat never pages twice.
     */
    fun decode(values: Map<String, Any?>): Queued? {
        val severity = values[KEY_SEVERITY] as? String ?: return null
        val category = values[KEY_CATEGORY] as? String ?: return null
        val title = values[KEY_TITLE] as? String ?: return null
        val body = values[KEY_BODY] as? String ?: return null
        val dedupe = values[KEY_DEDUPE] as? String ?: return null
        val tappedAt = (values[KEY_TAPPED_AT_MS] as? Number)?.toLong() ?: return null
        val retryIndex = (values[KEY_RETRY_INDEX] as? Number)?.toInt() ?: 0
        val tapElapsed = (values[KEY_TAP_ELAPSED_MS] as? Number)?.toLong()
        val tapBoot = (values[KEY_TAP_BOOT_COUNT] as? Number)?.toInt()
        val metadata = values.entries
            .filter { it.key.startsWith(METADATA_PREFIX) && it.value is String }
            .associate { it.key.removePrefix(METADATA_PREFIX) to it.value as String }
        return Queued(
            alert = AlertDto(
                childId = values[KEY_CHILD_ID] as? String,
                deviceId = values[KEY_DEVICE_ID] as? String,
                severity = severity,
                category = category,
                title = title,
                body = body,
                metadata = metadata,
                dedupeKey = dedupe,
            ),
            tappedAtMs = tappedAt,
            retryIndex = retryIndex,
            tap = if (tapElapsed != null && tapBoot != null) SosTap(tapElapsed, tapBoot) else null,
        )
    }
}
