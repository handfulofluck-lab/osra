package com.familyshield.agent.security

import android.content.Context
import android.util.Log
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.network.dto.AlertDto
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout

/**
 * #1305 Item 23 & #1647 Part 2: immediate best-effort alerts when protection is removed or pairing
 * is cleared via the parent-PIN flow (`PairingActivity` `REASON_REMOVE` / `REASON_REPAIR`).
 *
 * Kept separate from [TamperAlertWorker] so it posts immediately while the app process and device
 * credentials are still active before uninstall or `clearPairing()`.
 */
object UninstallAlertNotifier {

    const val TYPE_PROTECTION_REMOVED_FOR_UNINSTALL = "protection_removed_for_uninstall"
    const val TYPE_UNPAIRED_BY_PARENT_PIN = "unpaired_by_parent_pin"
    private const val DIRECT_TIMEOUT_MS = 4_000L
    private const val UNPAIR_TIMEOUT_MS = 3_500L
    private const val TAG = "UninstallAlertNotifier"

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    fun dedupeKey(deviceId: String?, eventAtMs: Long): String? {
        if (deviceId.isNullOrBlank() || eventAtMs <= 0L) return null
        return "$deviceId|$TYPE_PROTECTION_REMOVED_FOR_UNINSTALL|$eventAtMs"
    }

    fun unpairedDedupeKey(deviceId: String?, eventAtMs: Long): String? {
        if (deviceId.isNullOrBlank() || eventAtMs <= 0L) return null
        return "$deviceId|$TYPE_UNPAIRED_BY_PARENT_PIN|$eventAtMs"
    }

    fun buildAlert(childId: String, deviceId: String?, eventAtMs: Long): AlertDto = AlertDto(
        childId = childId,
        deviceId = deviceId,
        severity = "critical",
        category = "tamper",
        title = "OSRA protection turned off",
        body = "The parent PIN was used to turn off OSRA's protection on your child's device, " +
            "so the app can now be uninstalled. If you or another parent didn't do this, check the device.",
        metadata = mapOf(
            "type" to TYPE_PROTECTION_REMOVED_FOR_UNINSTALL,
            "titleKey" to "alertTitleProtectionRemovedForUninstall",
            "bodyKey" to "alertBodyProtectionRemovedForUninstall",
        ),
        dedupeKey = dedupeKey(deviceId, eventAtMs),
    )

    fun buildUnpairedAlert(
        childId: String,
        deviceId: String?,
        eventAtMs: Long,
        deviceFingerprint: String? = null,
    ): AlertDto = AlertDto(
        childId = childId,
        deviceId = deviceId,
        severity = "critical",
        category = "tamper",
        title = "Phone disconnected",
        body = "Your child's phone was disconnected. Lock, Ring and alerts won't reach it until you connect it again.",
        metadata = buildMap {
            put("type", TYPE_UNPAIRED_BY_PARENT_PIN)
            put("titleKey", "alertTitleUnpairedByParentPin")
            put("bodyKey", "alertBodyUnpairedByParentPin")
            deviceFingerprint?.takeIf { it.isNotBlank() }?.let { put("deviceFingerprint", it) }
        },
        dedupeKey = unpairedDedupeKey(deviceId, eventAtMs),
    )

    fun postProtectionRemovedImmediately(context: Context, eventAtMs: Long = System.currentTimeMillis()) {
        val appContext = context.applicationContext
        scope.launch {
            runCatching {
                withTimeout(DIRECT_TIMEOUT_MS) {
                    val entry = EntryPointAccessors.fromApplication(appContext, WorkerEntryPoint::class.java)
                    val settings = entry.agentSettings()
                    val childId = settings.childId() ?: return@withTimeout
                    val deviceId = settings.deviceId()
                    entry.apiService().postInternalAlert(buildAlert(childId, deviceId, eventAtMs))
                    Log.i(TAG, "protection-removed-for-uninstall alert posted")
                }
            }.onFailure { Log.w(TAG, "direct protection-removed-for-uninstall alert failed", it) }
        }
    }

    /**
     * #1647 Part 2 (Item C): awaited BEFORE `settings.clearPairing()` so the active device credentials
     * are still valid when notifying the parent that the phone is being disconnected for re-pair.
     */
    suspend fun postUnpairedByParentPinBeforeClear(
        context: Context,
        eventAtMs: Long = System.currentTimeMillis(),
    ) {
        val appContext = context.applicationContext
        withContext(Dispatchers.IO) {
            runCatching {
                withTimeout(UNPAIR_TIMEOUT_MS) {
                    val entry = EntryPointAccessors.fromApplication(appContext, WorkerEntryPoint::class.java)
                    val settings = entry.agentSettings()
                    val childId = settings.childId() ?: return@withTimeout
                    val deviceId = settings.deviceId()
                    val fp = com.familyshield.agent.setup.DeviceInstallationFingerprint.forContext(appContext)
                    entry.apiService().postInternalAlert(buildUnpairedAlert(childId, deviceId, eventAtMs, fp))
                    Log.i(TAG, "unpaired-by-parent-pin alert posted")
                }
            }.onFailure { Log.w(TAG, "direct unpaired-by-parent-pin alert failed", it) }
        }
    }
}
