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
import kotlinx.coroutines.withTimeout

/**
 * #1305 Item 23: immediate best-effort alert when device-admin protection is removed via the
 * parent-PIN removal flow (`PairingActivity` `REASON_REMOVE`), which is the required step before
 * Android allows OSRA to be uninstalled.
 *
 * Kept separate from [TamperAlertWorker] so it posts immediately while the app process is still
 * alive before uninstall, and records `protection_removed_for_uninstall` on the server so silence
 * escalates to `app_uninstalled` even if FCM/APNs push is unavailable.
 */
object UninstallAlertNotifier {

    const val TYPE_PROTECTION_REMOVED_FOR_UNINSTALL = "protection_removed_for_uninstall"
    private const val DIRECT_TIMEOUT_MS = 4_000L
    private const val TAG = "UninstallAlertNotifier"

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    fun dedupeKey(deviceId: String?, eventAtMs: Long): String? {
        if (deviceId.isNullOrBlank() || eventAtMs <= 0L) return null
        return "$deviceId|$TYPE_PROTECTION_REMOVED_FOR_UNINSTALL|$eventAtMs"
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
}
