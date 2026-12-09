package com.familyshield.agent.receivers

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto

/**
 * #1066 part A, the catch-up half. The broadcast receiver only hears an install while the process is
 * alive; MIUI and background-restricted devices drop it, so an app installed while the agent was down
 * never alerted. On every telemetry tick this asks the platform's own change feed
 * ([PackageManager.getChangedPackages]) instead, and decides from the package facts.
 *
 * The decision itself is [InstallCatchUpPolicy] — Android-free and unit-tested. This class is the
 * Android edge: read the cursor, enumerate, post, persist.
 */
class InstallCatchUp(
    private val context: Context,
    private val api: ApiService,
    private val settings: AgentSettings,
    private val nowMs: () -> Long = System::currentTimeMillis,
) {

    /**
     * One tick. Quiet unless the feed reports a package whose own `firstInstallTime` is at or after the
     * previous scan, which is what separates an install from an update of an app we already knew about.
     */
    suspend fun scan() {
        // `getChangedPackages` is API 26+; the agent's minSdk is 26 (flag-based getPackageInfo is valid ≥26).
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            Log.w(TAG, "changed-packages feed needs API 26+; skipping catch-up")
            return
        }
        val now = nowMs()
        val previousScanAt = settings.installScanAtMs()
        val previousSeq = settings.installScanSequence()
        val changed = runCatching {
            context.packageManager.getChangedPackages(previousSeq?.toInt() ?: 0)
        }.getOrNull()
        val reported = changed?.sequenceNumber?.toLong()
        val candidates = changed?.packageNames.orEmpty()

        val childId = settings.childId()
        val delivered = mutableListOf<Boolean>()
        if (childId != null) {
            // `distinct` because the same package can appear once per event in the feed.
            for (packageId in candidates.distinct()) {
                delivered += alertIfInstalledSince(
                    packageId = packageId,
                    previousScanAt = previousScanAt,
                    childId = childId,
                    now = now,
                )
            }
        }

        // #1638 (Codex): the cursor advances only when every alert in this tick was posted. Advancing past
        // a failed POST would mean the feed never reports that package again — the receiver records its
        // throttle timestamp on success for the same reason. A held cursor re-reads the same window next
        // tick; the packages that did succeed are silent under the 24 h throttle.
        if (InstallCatchUpPolicy.cursorMayAdvance(delivered)) {
            settings.recordInstallScan(now, InstallCatchUpPolicy.nextSequence(previousSeq, reported))
        } else {
            Log.w(TAG, "install catch-up held the cursor after a failed post; retrying next tick")
        }
    }

    /** Returns false only when the alert was needed and the POST failed; true for every other outcome. */
    private suspend fun alertIfInstalledSince(
        packageId: String,
        previousScanAt: Long?,
        childId: String,
        now: Long,
    ): Boolean {
        val info = packageFacts(packageId) ?: return true
        val lastAlert = settings.installAlertTimestamp(packageId)
        if (!InstallCatchUpPolicy.shouldAlert(
                packageId = packageId,
                firstInstallMs = info.firstInstallTime,
                lastScanAtMs = previousScanAt,
                selfPackage = context.packageName,
                lastAlertAtMs = lastAlert,
                nowMs = now,
            )
        ) {
            return true
        }
        val appInfo = info.applicationInfo
        val appName = if (appInfo != null) {
            runCatching { context.packageManager.getApplicationLabel(appInfo).toString() }.getOrDefault(packageId)
        } else {
            packageId
        }
        return runCatching {
            api.postInternalAlert(
                AlertDto(
                    childId = childId,
                    deviceId = settings.deviceId(),
                    severity = "info",
                    category = "install_request",
                    title = "New app installed",
                    body = "$appName ($packageId) was installed on this device",
                    metadata = mapOf("packageId" to packageId, "appName" to appName),
                ),
            )
        }.fold(
            onSuccess = {
                // Same rule as the receiver: the timestamp is recorded only on success, so a failed POST retries.
                settings.recordInstallAlert(packageId, now)
                true
            },
            onFailure = {
                Log.w(TAG, "install catch-up alert failed for $packageId")
                false
            },
        )
    }

    @Suppress("DEPRECATION") // flag-based getPackageInfo is deprecated at 33 but valid ≥26
    private fun packageFacts(packageId: String): PackageInfo? = runCatching {
        context.packageManager.getPackageInfo(packageId, 0)
    }.getOrNull()

    private companion object {
        const val TAG = "InstallCatchUp"
    }
}
