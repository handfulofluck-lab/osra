package com.familyshield.agent.receivers

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.util.Log
import com.familyshield.agent.data.InstallAlertState
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto

/**
 * #1066 part A — the one path that raises an `install_request` alert.
 *
 * Three producers can hear an install: the manifest receiver (when the process is alive), the
 * runtime receivers the accessibility service and the foreground service register (because since
 * Android 8 a manifest receiver does not get `PACKAGE_ADDED`), and the change-feed catch-up on the
 * telemetry tick. They must not each carry their own copy of the checks — that is how one producer
 * ends up throttled and another does not, or two of them page the parent twice for one install.
 *
 * **What is shared:** the F6 genuine-install check, the 24 h per-package throttle, the payload, the
 * package-keyed dedupe key, and the rule that the throttle timestamp moves only after an accepted
 * POST. **What is not:** the *candidate* — the broadcast paths decide from a broadcast, the catch-up
 * decides from `firstInstallTime` against the scan cursor ([InstallCatchUpPolicy]), so each keeps its
 * own selector and calls [deliver] only when its own policy says yes.
 */
class InstallAlertDelivery(
    private val context: Context,
    private val api: ApiService,
    private val settings: InstallAlertState,
    private val nowMs: () -> Long = System::currentTimeMillis,
) {

    /** What one delivery attempt settled. */
    enum class Outcome {
        /** Posted, or nothing needed posting (throttled, our own package, already gone). */
        SETTLED,

        /**
         * The alert was needed and did not go out — a failed POST, or package metadata that could
         * not be read. The caller must not move a cursor past this package.
         */
        RETRYABLE,
    }

    /**
     * The broadcast shape: an `ACTION_PACKAGE_ADDED` heard by any receiver.
     *
     * [replacing] is the broadcast's own `EXTRA_REPLACING`: an update is not an install.
     */
    suspend fun deliverFromBroadcast(packageId: String, replacing: Boolean): Outcome {
        val now = nowMs()
        val facts = packageFacts(packageId)
        if (facts is Facts.Absent) return Outcome.SETTLED // uninstalled before we got to it
        if (facts !is Facts.Present) return Outcome.RETRYABLE
        // osra-security#8 F6: any app can send this receiver an explicit PACKAGE_ADDED; the parent is
        // told only about a package PackageManager says is installed, and installed just now.
        if (!BroadcastGate.genuineInstall(
                BroadcastGate.PackageFacts(facts.info.firstInstallTime, facts.info.lastUpdateTime),
                now,
            )
        ) {
            Log.w(TAG, "PACKAGE_ADDED for a package not installed just now; no alert")
            return Outcome.SETTLED
        }
        return deliver(packageId, facts.info, replacing = replacing, now = now)
    }

    /**
     * The catch-up shape: the feed already decided this is an install (its `firstInstallTime` is at or
     * after the last scan), so the throttle is the only remaining gate.
     */
    suspend fun deliver(
        packageId: String,
        info: PackageInfo,
        replacing: Boolean = false,
        now: Long = nowMs(),
    ): Outcome {
        if (!InstallAlertPolicy.shouldAlert(
                packageId = packageId,
                replacing = replacing,
                selfPackage = context.packageName,
                lastAlertAtMs = settings.installAlertTimestamp(packageId),
                nowMs = now,
            )
        ) {
            return Outcome.SETTLED
        }
        val childId = settings.childId() ?: return Outcome.SETTLED
        val appName = appLabel(info, packageId)
        return try {
            api.postInternalAlert(
                AlertDto(
                    childId = childId,
                    deviceId = settings.deviceId(),
                    severity = "info",
                    category = "install_request",
                    title = "New app installed",
                    body = "$appName ($packageId) was installed on this device",
                    metadata = mapOf("packageId" to packageId, "appName" to appName),
                    // #1638 (Codex): one install event, one key, from every producer — so a duplicate
                    // observation, or a POST the server accepted whose response was lost, is a no-op
                    // instead of a second page.
                    dedupeKey = InstallAlertPolicy.dedupeKey(packageId, info.firstInstallTime),
                ),
            )
            // Recorded only on success: a failed POST must not start the 24 h throttle.
            settings.recordInstallAlert(packageId, now)
            Outcome.SETTLED
        } catch (e: Exception) {
            Log.w(TAG, "install alert failed for $packageId", e)
            Outcome.RETRYABLE
        }
    }

    /** The three outcomes of reading one package's metadata. */
    sealed interface Facts {
        data class Present(val info: PackageInfo) : Facts

        /** The package manager says there is no such package. */
        data object Absent : Facts

        /** The read failed for another reason, so the package may well be installed. */
        data object Retryable : Facts
    }

    @Suppress("DEPRECATION") // flag-based getPackageInfo is deprecated at 33 but valid ≥26
    fun packageFacts(packageId: String): Facts = try {
        Facts.Present(context.packageManager.getPackageInfo(packageId, 0))
    } catch (e: PackageManager.NameNotFoundException) {
        Facts.Absent
    } catch (e: Exception) {
        Log.w(TAG, "package metadata unreadable for $packageId", e)
        Facts.Retryable
    }

    private fun appLabel(info: PackageInfo, fallback: String): String {
        val appInfo = info.applicationInfo ?: return fallback
        return runCatching { context.packageManager.getApplicationLabel(appInfo).toString() }.getOrDefault(fallback)
    }

    private companion object {
        const val TAG = "InstallAlertDelivery"
    }
}
