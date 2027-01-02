package com.familyshield.agent.receivers

import android.content.Context
import android.os.Build
import android.provider.Settings
import android.util.Log
import com.familyshield.agent.data.InstallAlertState
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.telemetry.CapturedAt

/**
 * #1066 part A, the catch-up half. The broadcast receivers only hear an install while a process that
 * registered one is alive; MIUI and background-restricted devices drop them, so an app installed
 * while the agent was down could never alert. On every telemetry tick this asks the platform's own
 * change feed ([android.content.pm.PackageManager.getChangedPackages]) instead, and decides from the
 * package facts.
 *
 * The decision is [InstallCatchUpPolicy] and the delivery is [InstallAlertDelivery] — the same object
 * the broadcast producers use, so one install cannot be checked two different ways. This class is the
 * Android edge: read the cursor, enumerate, ask, persist.
 */
class InstallCatchUp(
    private val context: Context,
    api: ApiService,
    private val settings: InstallAlertState,
    private val nowMs: () -> Long = System::currentTimeMillis,
    private val bootCount: () -> Int? = { readBootCount(context) },
    /** Injected so a JVM test can reach the path: `Build.VERSION.SDK_INT` is 0 outside a device. */
    private val sdkInt: Int = Build.VERSION.SDK_INT,
    /** The platform call, injectable so a JVM test never has to name `PackageManager.ChangedPackages`. */
    private val feed: (Int) -> FeedSnapshot = { sequence -> readFeed(context, sequence) },
    clock: () -> CapturedAt = { CapturedAt.now(context) },
) {

    /** What one call to the platform change feed produced, in types a JVM test can build. */
    sealed interface FeedSnapshot {
        /** The read threw. The window between the last scan and now is unknown. */
        data object Failed : FeedSnapshot

        /** The platform answered null: nothing changed since that sequence. */
        data object Nothing : FeedSnapshot

        /** At least one package changed, and this is the feed's new position. */
        data class Changed(val sequence: Long, val packages: List<String>) : FeedSnapshot
    }

    private val delivery = InstallAlertDelivery(context, api, settings, nowMs, clock)

    /**
     * One tick. Quiet unless the feed reports a package whose own `firstInstallTime` is at or after the
     * previous scan, which is what separates an install from an update of an app we already knew about.
     */
    suspend fun scan() {
        // `getChangedPackages` is API 26+; the agent's minSdk is 26, so this is belt and braces.
        if (sdkInt < Build.VERSION_CODES.O) {
            Log.w(TAG, "changed-packages feed needs API 26+; skipping catch-up")
            return
        }
        // Not paired yet: nothing to attribute an alert to, and advancing the watermark here would
        // swallow every install from before pairing. Leave the tick unrecorded and catch up later.
        if (settings.childId() == null) return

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
        val snapshot = feed(querySeq)
        val read: InstallCatchUpPolicy.FeedRead = when (snapshot) {
            InstallCatchUp.FeedSnapshot.Failed -> InstallCatchUpPolicy.FeedRead.Failed
            InstallCatchUp.FeedSnapshot.Nothing -> InstallCatchUpPolicy.FeedRead.Empty(null)
            is InstallCatchUp.FeedSnapshot.Changed -> InstallCatchUpPolicy.FeedRead.Changed(snapshot.sequence)
        }
        val reported = (read as? InstallCatchUpPolicy.FeedRead.Changed)?.sequence
        val candidates = (snapshot as? InstallCatchUp.FeedSnapshot.Changed)?.packages.orEmpty()

        val delivered = mutableListOf<Boolean>()
        // `distinct` because the same package can appear once per event in the feed.
        for (packageId in candidates.distinct()) {
            delivered += handleCandidate(packageId = packageId, previousScanAt = previousScanAt, now = now)
        }

        if (InstallCatchUpPolicy.tickOutcome(read, delivered) == InstallCatchUpPolicy.TickOutcome.ADVANCE) {
            settings.recordInstallScan(
                scanAtMs = now,
                sequence = InstallCatchUpPolicy.nextSequence(previousSeq, reported, resetSequence),
                bootCount = currentBoot,
                period = settings.consentPeriodSync(),
            )
        } else {
            Log.w(TAG, "install catch-up held the watermark (read=$read, delivered=$delivered); retrying next tick")
        }
    }

    /** Returns false only when the alert was needed and could not be settled; true for every other outcome. */
    private suspend fun handleCandidate(packageId: String, previousScanAt: Long?, now: Long): Boolean {
        // osra-security#136 (Codex): "the package is gone" and "I could not read the package" used to
        // be the same null, so a transient lookup let the cursor pass an app that may be installed.
        val info = when (val facts = delivery.packageFacts(packageId)) {
            is InstallAlertDelivery.Facts.Present -> facts.info
            InstallAlertDelivery.Facts.Absent -> return true // the feed's report is stale; nothing to alert
            InstallAlertDelivery.Facts.Retryable -> return false
        }
        if (!InstallCatchUpPolicy.shouldAlert(
                packageId = packageId,
                firstInstallMs = info.firstInstallTime,
                lastScanAtMs = previousScanAt,
                selfPackage = context.packageName,
                lastAlertAtMs = settings.installAlertTimestamp(packageId),
                nowMs = now,
            )
        ) {
            return true
        }
        val capture = delivery.waitingCapture(packageId) ?: InstallCapture(settings.installScanPeriod(), at = null, planVersion = null)
        return delivery.deliver(packageId, info, capture, replacing = false, now = now) == InstallAlertDelivery.Outcome.SETTLED
    }

    private companion object {
        const val TAG = "InstallCatchUp"

        /** The boot-scoped identity the change-feed sequence belongs to, or null when unreadable. */
        fun readBootCount(context: Context): Int? = runCatching {
            Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT)
        }.getOrNull()?.takeIf { it > 0 }

        /** The one production call to the platform feed; a throw is a distinct outcome, not "empty". */
        fun readFeed(context: Context, sequence: Int): FeedSnapshot = try {
            val changed = context.packageManager.getChangedPackages(sequence)
            if (changed == null) {
                FeedSnapshot.Nothing
            } else {
                FeedSnapshot.Changed(changed.sequenceNumber.toLong(), changed.packageNames)
            }
        } catch (e: Exception) {
            Log.w(TAG, "changed-packages read failed; holding the watermark", e)
            FeedSnapshot.Failed
        }
    }
}
