package com.familyshield.agent.receivers

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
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
    private val bootCount: () -> Int? = { readBootCount(context) },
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
        // Not paired yet: nothing to attribute an alert to, and advancing the watermark here would
        // swallow every install from before pairing. Leave the tick unrecorded and catch up later.
        val childId = settings.childId() ?: return

        val now = nowMs()
        val previousScanAt = settings.installScanAtMs()
        val previousSeq = settings.installScanSequence()
        val storedBoot = settings.installScanBoot()
        val currentBoot = bootCount()
        val querySeq = InstallCatchUpPolicy.cursorForQuery(previousSeq, storedBoot, currentBoot)
        val resetSequence = InstallCatchUpPolicy.sequenceIsStale(previousSeq, storedBoot, currentBoot)

        // #1638 (Codex): a read that threw says nothing about what changed. Treating it as an empty
        // feed moved `lastScanAt` past whatever happened in the gap, so those installs would never
        // alert. Hold the watermark and try again on the next tick. One call only — a second read can
        // return a different window, and then the sequence and the package list disagree.
        val result = runCatching { context.packageManager.getChangedPackages(querySeq) }
        val feed = result.getOrNull()
        val read: InstallCatchUpPolicy.FeedRead = when {
            result.isFailure -> {
                Log.w(TAG, "changed-packages read failed; holding the watermark", result.exceptionOrNull())
                InstallCatchUpPolicy.FeedRead.Failed
            }
            // A successful null is the platform saying "nothing changed since that sequence".
            feed == null -> InstallCatchUpPolicy.FeedRead.Empty(null)
            else -> InstallCatchUpPolicy.FeedRead.Changed(feed.sequenceNumber.toLong())
        }
        val reported = when (read) {
            is InstallCatchUpPolicy.FeedRead.Changed -> read.sequence
            is InstallCatchUpPolicy.FeedRead.Empty -> read.sequence
            InstallCatchUpPolicy.FeedRead.Failed -> null
        }
        val candidates = if (read is InstallCatchUpPolicy.FeedRead.Failed) {
            emptyList()
        } else {
            feed?.packageNames.orEmpty()
        }

        val delivered = mutableListOf<Boolean>()
        // `distinct` because the same package can appear once per event in the feed.
        for (packageId in candidates.distinct()) {
            delivered += alertIfInstalledSince(
                packageId = packageId,
                previousScanAt = previousScanAt,
                childId = childId,
                now = now,
            )
        }

        if (InstallCatchUpPolicy.tickOutcome(read, delivered) == InstallCatchUpPolicy.TickOutcome.ADVANCE) {
            settings.recordInstallScan(
                scanAtMs = now,
                sequence = InstallCatchUpPolicy.nextSequence(previousSeq, reported, resetSequence),
                bootCount = currentBoot,
            )
        } else {
            Log.w(TAG, "install catch-up held the watermark (read=$read, delivered=$delivered); retrying next tick")
        }
    }

    /** Returns false only when the alert was needed and the POST failed, or the facts could not be read. */
    private suspend fun alertIfInstalledSince(
        packageId: String,
        previousScanAt: Long?,
        childId: String,
        now: Long,
    ): Boolean {
        // osra-security#136 (Codex): "the package is gone" and "I could not read the package" used to
        // be the same null, so a transient lookup let the cursor pass an app that may well be
        // installed. Absence is finished; a failed read is retried.
        val info = when (val facts = packageFacts(packageId)) {
            is Facts.Present -> facts.info
            Facts.Absent -> return true // the feed's report is stale; there is nothing to alert
            Facts.Retryable -> return false
        }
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
                    // #1638 (Codex): the receiver posts the same key for the same install event, so a
                    // duplicate observation — or a lost response after the server accepted the first
                    // POST — is a no-op instead of a second page.
                    dedupeKey = InstallAlertPolicy.dedupeKey(packageId, info.firstInstallTime),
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

    /** The three outcomes of reading one candidate's metadata; see [InstallCatchUpPolicy.FactsRead]. */
    private sealed interface Facts {
        data class Present(val info: PackageInfo) : Facts

        /** The package manager says there is no such package: the feed's report is stale. */
        data object Absent : Facts

        /** Anything else: the read may succeed next tick, so the cursor must not pass this package. */
        data object Retryable : Facts
    }

    @Suppress("DEPRECATION") // flag-based getPackageInfo is deprecated at 33 but valid ≥26
    private fun packageFacts(packageId: String): Facts = try {
        Facts.Present(context.packageManager.getPackageInfo(packageId, 0))
    } catch (e: PackageManager.NameNotFoundException) {
        Facts.Absent
    } catch (e: Exception) {
        Log.w(TAG, "package metadata unreadable for $packageId; holding the tick", e)
        Facts.Retryable
    }

    private companion object {
        const val TAG = "InstallCatchUp"

        /** The boot-scoped identity the change-feed sequence belongs to, or null when unreadable. */
        fun readBootCount(context: Context): Int? = runCatching {
            Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT)
        }.getOrNull()?.takeIf { it > 0 }
    }
}
