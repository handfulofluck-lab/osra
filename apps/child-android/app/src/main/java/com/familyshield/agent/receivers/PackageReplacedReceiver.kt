package com.familyshield.agent.receivers

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.WorkScheduler
import com.familyshield.agent.update.ChildUpdateSchedule
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.security.TamperAlertDedupe
import com.familyshield.agent.setup.BatteryExemptionWatchdog
import com.familyshield.agent.setup.ChildNoticeReminder
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Feature #19 tamper: fires when the agent's own package is replaced and fire-and-forget
 * HMAC-POSTs an informational tamper alert so parents see agent churn on the device. Not
 * throttled — the event fires at most once per actual replace.
 * // NOTE: Android exposes no way to distinguish an update from a sideloaded reinstall here
 * (both come through as ACTION_MY_PACKAGE_REPLACED), so the alert says "reinstalled/updated".
 */
open class PackageReplacedReceiver : BroadcastReceiver() {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override fun onReceive(context: Context, intent: Intent) {
        // osra-security#8 F6: exported for the system's broadcast, so the one action only.
        if (!BroadcastGate.accepts(Intent.ACTION_MY_PACKAGE_REPLACED, intent.action)) return
        val entryPoint = EntryPointAccessors.fromApplication(context, WorkerEntryPoint::class.java)
        // NOTE: goAsync keeps the broadcast alive for the (best-effort) network call.
        val pending = goAsync()
        scope.launch {
            try {
                alert(context, entryPoint.apiService(), entryPoint.agentSettings())
            } finally {
                // #1636: the update is exactly when MIUI removes the exemption (osra-security#78, 7551266803).
                // Runs after the alert so a battery read cannot delay it, and shares the watchdog's persisted
                // state with the boot path, so a boot and a replace in the same minute report once.
                try {
                    BatteryExemptionWatchdog.check(
                        context,
                        entryPoint.agentSettings(),
                        BatteryExemptionWatchdog.REASON_PACKAGE_REPLACED,
                    )
                } catch (t: Throwable) {
                    Log.e(TAG, "battery exemption check failed after replace", t)
                }
                pending.finish()
            }
        }
    }

    /** Posts the tamper alert when the device is in verified S1; keeps schedules armed when managed. */
    protected open suspend fun alert(context: Context, api: ApiService, settings: AgentSettings) {
        if (!settings.isManagedToStartNew()) return
        // osra-security#8 F6: only when our own package really was replaced just now, not on a sent intent.
        val nowMs = System.currentTimeMillis()
        if (!BroadcastGate.genuineSelfReplace(ownFacts(context), nowMs)) {
            Log.w(TAG, "MY_PACKAGE_REPLACED without a recent update; no alert")
            return
        }
        // #1374: a phone paired before the notice existed gets one notification that opens it.
        runCatching {
            val rules = EntryPointAccessors.fromApplication(context, WorkerEntryPoint::class.java).ruleRepository()
            ChildNoticeReminder.showIfWaiting(context, teen = rules.currentRules()?.teenNotice == true)
        }
        val childId = settings.childId() ?: return
        val deviceId = settings.deviceId()
        val lastUpdateMs = ownFacts(context)?.lastUpdateMs ?: nowMs
        // #1151: an in-place update can carry new rules; the unique durable worker also retries a failed save.
        WorkScheduler.syncNowAtStartup(context)
        // #1658 (Codex's review): re-register all background work on an in-place update, so a paired phone that
        // updates drops the old network-constrained jobs at once instead of at the next boot or pairing.
        runCatching { WorkScheduler.scheduleAll(context) }
        runCatching { com.familyshield.agent.services.PendingPingWorker.schedule(context) }
        runCatching { ChildUpdateSchedule.schedule(context) }
        if (!settings.isSignAndUploadAllowed()) return
        runCatching {
            api.postInternalAlert(replacedAlert(childId, deviceId, lastUpdateMs))
        }
        onGenuinePackageReplaced(context, settings)
    }

    protected open suspend fun onGenuinePackageReplaced(context: Context, settings: AgentSettings) = Unit

    @Suppress("DEPRECATION") // flag-based getPackageInfo is deprecated at 33 but valid ≥26
    private fun ownFacts(context: Context): BroadcastGate.PackageFacts? = runCatching {
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        BroadcastGate.PackageFacts(firstInstallMs = info.firstInstallTime, lastUpdateMs = info.lastUpdateTime)
    }.getOrNull()

    private companion object {
        const val TAG = "PackageReplacedReceiver"
    }
}

/** The informational "updated" alert for the parent, sent only after a genuine package replacement. */
internal fun replacedAlert(
    childId: String,
    deviceId: String?,
    lastUpdateMs: Long,
    build: Int = BuildConfig.VERSION_CODE,
) = AlertDto(
    childId = childId,
    deviceId = deviceId,
    severity = "info",
    category = "tamper",
    title = "Agent updated",
    body = "OSRA agent was reinstalled/updated",
    // #1799: the new build number, so the parent reads which build is installed now.
    metadata = mapOf("type" to "replaced", "build" to build.toString()),
    // #1305 Item 30 (Ahmed 7298977662): key on PackageInfo.lastUpdateTime so duplicate
    // broadcasts for the same update dedupe while a new update mints a new key.
    dedupeKey = TamperAlertDedupe.packageReplacedKey(deviceId, lastUpdateMs),
)
