package com.familyshield.agent.receivers

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.util.Log
import com.familyshield.agent.data.InstallAlertState
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.telemetry.AppLabelPolicy
import com.familyshield.agent.telemetry.CapturedAt
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.withTimeout
import retrofit2.HttpException

/**
 * When an app was seen to be installed. [at] and [planVersion] are null when only the catch-up found it: then nobody
 * knows whether that was before, in or after a pause, and without a number the server takes it when none runs.
 */
data class InstallCapture(val consentPeriod: String?, val at: CapturedAt?, val planVersion: Int?)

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
    private val clock: () -> CapturedAt = { CapturedAt.now(context) },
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
        val capture = InstallCapture(settings.consentPeriodSync(), clock(), settings.planVersionSync())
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
        val outcome = deliver(packageId, facts.info, capture, replacing = replacing, now = now)
        // For the catch-up, which hears of the app later and cannot know when it came.
        val key = waitingKey(packageId)
        if (outcome == Outcome.RETRYABLE) waiting[key] = capture else waiting.remove(key)
        return outcome
    }

    /**
     * The catch-up shape: the feed already decided this is an install (its `firstInstallTime` is at or
     * after the last scan), so the throttle is the only remaining gate.
     */
    suspend fun deliver(
        packageId: String,
        info: PackageInfo,
        capture: InstallCapture,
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
        // #442: settled, not retried: an app installed before Agree is not reported later.
        if (!settings.appInfoShared()) return Outcome.SETTLED
        // #1066 E blocker (Neon, adcfca98 finding 2): the label, or nothing — never the package id in the
        // position where the parent reads an app's name. When it is unusable the server sends the Bureau's
        // NoName sentence, and the English body keeps the package id in the parenthesised detail only.
        val appLabel = appLabel(info, packageId)
        return try {
            val alert = AlertDto(
                childId = childId,
                deviceId = settings.deviceId(),
                severity = "info",
                category = "install_request",
                title = "New app installed",
                body = if (appLabel != null) {
                    "$appLabel ($packageId) was installed on this device"
                } else {
                    "A new app ($packageId) was installed on this device"
                },
                metadata = buildMap {
                    put("packageId", packageId)
                    if (appLabel != null) put("appName", appLabel)
                },
                // #1638 (Codex): one install event, one key, from every producer — so a duplicate
                // observation, or a POST the server accepted whose response was lost, is a no-op
                // instead of a second page.
                dedupeKey = InstallAlertPolicy.dedupeKey(packageId, info.firstInstallTime),
                consentPeriod = capture.consentPeriod,
                // Measured again for every try.
                capturedAgoMs = capture.at?.agoMs(clock()),
            )
            withTimeout(CapturedAt.SEND_TIMEOUT_MS) { api.postInternalAlert(alert, capture.planVersion) }
            // Recorded only on success: a failed POST must not start the 24 h throttle.
            settings.recordInstallAlert(packageId, now)
            Outcome.SETTLED
        } catch (e: Exception) {
            Log.w(TAG, "install alert failed for $packageId", e)
            // Refused for good, as an app from an earlier settings period is: it must not hold up the ones after it.
            if ((e as? HttpException)?.code() == 403) Outcome.SETTLED else Outcome.RETRYABLE
        }
    }

    /** What a broadcast knew about this app while its alert waits, or null. */
    suspend fun waitingCapture(packageId: String): InstallCapture? = waiting[waitingKey(packageId)]

    /** With the pairing, so it is never used for the next one. */
    private suspend fun waitingKey(packageId: String) = "${settings.childId()}:${settings.deviceId()}:$packageId"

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

    /**
     * The app's label, or null when there is none worth showing (#1066 E blocker, Neon adcfca98 finding 2).
     *
     * `getApplicationLabel` returns the package id for an APK with no `android:label`, and a lookup error used
     * to fall back to it. Either way the caller would have put a package id where the parent reads a name, and
     * the Bureau's `{app}` is the label or the NoName sentence — never the id.
     */
    private fun appLabel(info: PackageInfo, packageId: String): String? {
        val appInfo = info.applicationInfo ?: return null
        return AppLabelPolicy.labelOrNull(
            raw = runCatching { context.packageManager.getApplicationLabel(appInfo).toString() }.getOrNull(),
            packageId = packageId,
        )
    }

    private companion object {
        const val TAG = "InstallAlertDelivery"

        /** Installs heard by this process whose alert did not go out yet. */
        val waiting = ConcurrentHashMap<String, InstallCapture>()
    }
}
