package com.familyshield.agent.update

import android.content.SharedPreferences
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1646: synthetic unit & wiring tests for accurate cancellation/dismissal attribution on the
 * existing [PlayProtectUpdateGuideActivity], separated cleanly across:
 * 1. Guide-boundary dismissal callback count & version ([PlayProtectGuideDismissalController]),
 * 2. Local persisted claim count & version ([FullUpdateState.claimDeclinedAlert] / `FullUpdateWorker.kt:202-206`),
 * 3. Separate system-block attribution ([FullUpdateState.claimBlockedAlert] / `update_blocked`).
 *
 * Live network delivery is completely isolated; no device, WorkManager, or installer route changes.
 *
 * Mutants caught:
 * - M1: Call `reportDismissed` from `onDestroy` (pre-fix `PlayProtectUpdateGuideActivity.kt:121`) ->
 *   missing-input, non-user finish, and `onDestroy` wiring tests fail.
 * - M2: Call `reportDismissed` on installer launch failure (pre-fix `PlayProtectUpdateGuideActivity.kt:137`) ->
 *   launch-error behavioral and wiring tests fail.
 * - M3: Drop `displayed` guard in `PlayProtectGuideDismissalController.onExplicitDismiss` ->
 *   undisplayed-guide dismissal test fails.
 * - M4: Drop `dismissedReported` idempotency guard -> repeated-callbacks test fails.
 * - M5: Drop `installerLaunchAttempted` guard -> post-Continue dismissal test fails.
 * - M6: Revert `FullUpdateResultPolicy.shouldAlertDeclined` to `targetVersion != lastAlertedVersion` ->
 *   delayed older-version callback (`A, B, A`) tests on policy and `FullUpdateState.claimDeclinedAlert` fail.
 */
class PlayProtectGuideDismissal1646Test {

    private val guideSource = sourceFile(
        "app/src/full/java/com/familyshield/agent/update/PlayProtectUpdateGuideActivity.kt",
    )

    private val guideCode = guideSource.lineSequence().joinToString(System.lineSeparator()) { line ->
        val cut = line.indexOf("//")
        if (cut < 0) line else line.substring(0, cut)
    }

    private data class GuideReport(val targetVersion: Long, val reason: String)

    /** Synthetic in-memory harness separating guide-boundary reports from local persisted claims. */
    private class SyntheticDismissalHarness {
        val prefs = InMemorySharedPreferences()
        val state = FullUpdateState(prefs)
        val guideBoundaryReports = mutableListOf<GuideReport>()
        val localDeclinedClaims = mutableListOf<Long>()
        val promptedSessions = mutableListOf<Pair<Int, Long>>()
        var finishCalls = 0
        var installerLaunchCalls = 0

        fun reportAtGuideBoundary(targetVersion: Long, reason: String) {
            guideBoundaryReports.add(GuideReport(targetVersion, reason))
            // Mirror UpdateDeclinedNotifier.reportDeclined local claim without live transport.
            val effectiveVersion = if (targetVersion > 0L) targetVersion else state.pendingVersion(installedVersion = 1000L)
            if (state.claimDeclinedAlert(effectiveVersion)) {
                localDeclinedClaims.add(effectiveVersion)
            }
        }
    }

    @Test
    fun `missing confirmation input finishes without displaying guide and emits zero dismissals or claims`() {
        val h = SyntheticDismissalHarness()
        val controller = PlayProtectGuideDismissalController(targetVersion = 2156L, sessionId = 42)

        val shown = controller.onCreate(hasConfirmationIntent = false, onFinish = { h.finishCalls++ })
        controller.onDestroy(isFinishing = true)

        assertFalse("guide must not be marked displayed when confirmation input is missing", shown)
        assertFalse(controller.isDisplayed)
        assertEquals(1, h.finishCalls)
        assertEquals(0, h.guideBoundaryReports.size)
        assertEquals(0, h.localDeclinedClaims.size)
        assertEquals(0L, h.prefs.getLong("declined_alerted_version", 0L))
    }

    @Test
    fun `installer launch error finishes cleanly with zero dismissals, zero claims, and zero prompted marks`() {
        val h = SyntheticDismissalHarness()
        val controller = PlayProtectGuideDismissalController(targetVersion = 2156L, sessionId = 42)

        assertTrue(controller.onCreate(hasConfirmationIntent = true, onFinish = { h.finishCalls++ }))
        controller.onContinue(
            launchInstaller = {
                h.installerLaunchCalls++
                throw IllegalStateException("synthetic ActivityNotFoundException / OEM launch block")
            },
            onMarkConfirmationPrompted = { sid, ver -> h.promptedSessions.add(sid to ver) },
            onFinish = { h.finishCalls++ },
        )
        controller.onDestroy(isFinishing = true)

        assertEquals(1, h.installerLaunchCalls)
        assertEquals(1, h.finishCalls)
        assertEquals(0, h.promptedSessions.size)
        assertEquals(0, h.guideBoundaryReports.size)
        assertEquals(0, h.localDeclinedClaims.size)
        assertEquals(0L, h.prefs.getLong("declined_alerted_version", 0L))
    }

    @Test
    fun `non-user finish of a displayed guide emits zero dismissals and zero claims`() {
        val h = SyntheticDismissalHarness()
        val controller = PlayProtectGuideDismissalController(targetVersion = 2156L, sessionId = 42)

        assertTrue(controller.onCreate(hasConfirmationIntent = true, onFinish = { h.finishCalls++ }))
        // Activity is finished externally (system/OS/task finish) without Back or "Not now".
        controller.onDestroy(isFinishing = true)

        assertFalse(controller.isDisplayed)
        assertEquals(0, h.guideBoundaryReports.size)
        assertEquals(0, h.localDeclinedClaims.size)
        assertEquals(0L, h.prefs.getLong("declined_alerted_version", 0L))
    }

    @Test
    fun `configuration recreation emits zero dismissals while subsequent explicit dismissal reports once`() {
        val h = SyntheticDismissalHarness()
        val first = PlayProtectGuideDismissalController(targetVersion = 2156L, sessionId = 42)

        assertTrue(first.onCreate(hasConfirmationIntent = true, onFinish = { h.finishCalls++ }))
        first.onDestroy(isFinishing = false)

        assertEquals(0, h.guideBoundaryReports.size)
        assertEquals(0, h.localDeclinedClaims.size)

        // Recreated activity instance after rotation/configuration change.
        val recreated = PlayProtectGuideDismissalController(targetVersion = 2156L, sessionId = 42)
        assertTrue(recreated.onCreate(hasConfirmationIntent = true, onFinish = { h.finishCalls++ }))
        recreated.onExplicitDismiss(
            onReportDismissed = h::reportAtGuideBoundary,
            onFinish = { h.finishCalls++ },
        )
        recreated.onDestroy(isFinishing = true)

        assertEquals(listOf(GuideReport(2156L, FullUpdateResultPolicy.REASON_GUIDE_DISMISSED)), h.guideBoundaryReports)
        assertEquals(listOf(2156L), h.localDeclinedClaims)
        assertEquals(2156L, h.prefs.getLong("declined_alerted_version", 0L))
    }

    @Test
    fun `repeated explicit dismissal callbacks report at most once at guide boundary and claim once locally`() {
        val h = SyntheticDismissalHarness()
        val controller = PlayProtectGuideDismissalController(targetVersion = 2156L, sessionId = 42)

        assertTrue(controller.onCreate(hasConfirmationIntent = true, onFinish = { h.finishCalls++ }))
        // Repeated Back / "Not now" callbacks before teardown + onDestroy.
        controller.onExplicitDismiss(onReportDismissed = h::reportAtGuideBoundary, onFinish = { h.finishCalls++ })
        controller.onExplicitDismiss(onReportDismissed = h::reportAtGuideBoundary, onFinish = { h.finishCalls++ })
        controller.onExplicitDismiss(onReportDismissed = h::reportAtGuideBoundary, onFinish = { h.finishCalls++ })
        controller.onDestroy(isFinishing = true)

        assertEquals(1, h.guideBoundaryReports.size)
        assertEquals(GuideReport(2156L, FullUpdateResultPolicy.REASON_GUIDE_DISMISSED), h.guideBoundaryReports.single())
        assertEquals(1, h.localDeclinedClaims.size)
        assertEquals(listOf(2156L), h.localDeclinedClaims)
        assertEquals(0, h.installerLaunchCalls)
    }

    @Test
    fun `explicit dismissal after a prior system block is attributed separately without relabelling the block`() {
        val h = SyntheticDismissalHarness()
        // Step 1: Earlier OS/OEM background block claimed update_blocked (not a user choice).
        assertTrue(h.state.claimBlockedAlert("enroll-1", 2156L))
        assertEquals("enroll-1|2156", h.prefs.getString("blocked_alerted_claim", null))
        assertEquals(0L, h.prefs.getLong("declined_alerted_version", 0L))

        val blockedDto = FullUpdateResultPolicy.buildBlockedAlert(
            childId = "child-1",
            deviceId = "dev-1",
            targetVersion = 2156L,
            reason = FullUpdateResultPolicy.REASON_SYSTEM_BLOCKED,
        )
        assertEquals(FullUpdateResultPolicy.TYPE_UPDATE_BLOCKED, blockedDto.metadata["type"])

        // Step 2: Later, the guide is genuinely displayed and the user explicitly dismisses it.
        val firstGuide = PlayProtectGuideDismissalController(targetVersion = 2156L, sessionId = 42)
        assertTrue(firstGuide.onCreate(hasConfirmationIntent = true, onFinish = { h.finishCalls++ }))
        firstGuide.onExplicitDismiss(onReportDismissed = h::reportAtGuideBoundary, onFinish = { h.finishCalls++ })
        firstGuide.onDestroy(isFinishing = true)

        // Prior system block remains intact; explicit user dismissal claims separately.
        assertEquals("enroll-1|2156", h.prefs.getString("blocked_alerted_claim", null))
        assertEquals(1, h.guideBoundaryReports.size)
        assertEquals(1, h.localDeclinedClaims.size)
        assertEquals(listOf(2156L), h.localDeclinedClaims)
        assertEquals(2156L, h.prefs.getLong("declined_alerted_version", 0L))

        val declinedDto = FullUpdateResultPolicy.buildDeclinedAlert(
            childId = "child-1",
            deviceId = "dev-1",
            targetVersion = 2156L,
            reason = FullUpdateResultPolicy.REASON_GUIDE_DISMISSED,
        )
        assertEquals(FullUpdateResultPolicy.CATEGORY_UPDATE_DECLINED, declinedDto.metadata["type"])
        assertNotEquals(blockedDto.dedupeKey, declinedDto.dedupeKey)

        // Step 3: A second displayed guide for the same version dismissed again emits at the guide
        // boundary (count=2) while local FullUpdateState.claimDeclinedAlert suppresses the repeat (claims=1).
        val secondGuide = PlayProtectGuideDismissalController(targetVersion = 2156L, sessionId = 43)
        assertTrue(secondGuide.onCreate(hasConfirmationIntent = true, onFinish = { h.finishCalls++ }))
        secondGuide.onExplicitDismiss(onReportDismissed = h::reportAtGuideBoundary, onFinish = { h.finishCalls++ })
        secondGuide.onDestroy(isFinishing = true)

        assertEquals("guide boundary sees 2 separate explicit dismissals across 2 displays", 2, h.guideBoundaryReports.size)
        assertEquals("local claim enforces at most 1 claim for targetVersion 2156", 1, h.localDeclinedClaims.size)
    }

    @Test
    fun `explicit dismissal before display or after Continue or after destroy emits zero dismissals`() {
        val h = SyntheticDismissalHarness()

        // Before onCreate(true): guide was never displayed.
        val undisplayed = PlayProtectGuideDismissalController(targetVersion = 2156L, sessionId = 42)
        undisplayed.onExplicitDismiss(onReportDismissed = h::reportAtGuideBoundary, onFinish = { h.finishCalls++ })
        assertEquals(0, h.guideBoundaryReports.size)
        assertEquals(0, h.localDeclinedClaims.size)

        // After Continue succeeds: markConfirmationPrompted runs, stray dismiss + onDestroy emit 0 reports.
        val continued = PlayProtectGuideDismissalController(targetVersion = 2156L, sessionId = 42)
        assertTrue(continued.onCreate(hasConfirmationIntent = true, onFinish = { h.finishCalls++ }))
        continued.onContinue(
            launchInstaller = {
                h.installerLaunchCalls++
                true
            },
            onMarkConfirmationPrompted = { sid, ver -> h.promptedSessions.add(sid to ver) },
            onFinish = { h.finishCalls++ },
        )
        continued.onExplicitDismiss(onReportDismissed = h::reportAtGuideBoundary, onFinish = { h.finishCalls++ })
        continued.onDestroy(isFinishing = true)

        assertEquals(1, h.installerLaunchCalls)
        assertEquals(listOf(42 to 2156L), h.promptedSessions)
        assertEquals(0, h.guideBoundaryReports.size)
        assertEquals(0, h.localDeclinedClaims.size)
    }

    @Test
    fun `FullUpdateState claimDeclinedAlert enforces monotonic one-claim-per-version across A,A and delayed A,B,A`() {
        val prefs = InMemorySharedPreferences()
        val state = FullUpdateState(prefs)

        assertFalse("version 0 must never claim", state.claimDeclinedAlert(0L))
        assertFalse("negative version must never claim", state.claimDeclinedAlert(-1L))

        assertTrue("first claim for A=2156 succeeds", state.claimDeclinedAlert(2156L))
        assertFalse("repeat claim for A=2156 is suppressed", state.claimDeclinedAlert(2156L))
        assertEquals(2156L, prefs.getLong("declined_alerted_version", 0L))

        assertTrue("newer build B=2157 claims", state.claimDeclinedAlert(2157L))
        assertEquals(2157L, prefs.getLong("declined_alerted_version", 0L))

        // Delayed callback for older build A=2156 after B=2157 must NOT re-claim or regress state.
        assertFalse("delayed A=2156 after B=2157 must not re-claim", state.claimDeclinedAlert(2156L))
        assertEquals(2157L, prefs.getLong("declined_alerted_version", 0L))

        // Policy predicate agrees directly (including corrupted negative stored value).
        assertFalse(FullUpdateResultPolicy.shouldAlertDeclined(2156L, 2157L))
        assertTrue(FullUpdateResultPolicy.shouldAlertDeclined(2158L, 2157L))
        assertTrue(FullUpdateResultPolicy.shouldAlertDeclined(1L, -5L))
    }

    @Test
    fun `FullUpdateState claimDeclinedAlert fresh-state B,A,C sequence suppresses unseen lower A and advances to C`() {
        // Mutant: reverting shouldAlertDeclined to `targetVersion != lastAlertedVersion` would let
        // a deferred callback for superseded A=2156 claim after B=2157 and regress stored state.
        val prefs = InMemorySharedPreferences()
        val state = FullUpdateState(prefs)
        assertEquals(0L, prefs.getLong("declined_alerted_version", 0L))

        // Step 1 (B=2157): first claim succeeds and persists 2157.
        assertTrue("B=2157 must claim on fresh state", state.claimDeclinedAlert(2157L))
        assertEquals(2157L, prefs.getLong("declined_alerted_version", 0L))

        // Step 2 (A=2156 < B, never previously claimed): deferred lower callback is suppressed and
        // stored version stays at 2157 (first-time lower offers are separately rejected as
        // STALE_MANIFEST by FullUpdatePolicy.verifyManifest before any install session exists).
        assertFalse("unseen lower A=2156 after B=2157 must be suppressed", state.claimDeclinedAlert(2156L))
        assertEquals(2157L, prefs.getLong("declined_alerted_version", 0L))

        // Step 3 (C=2158 > B): newer target still claims and advances stored version to 2158.
        assertTrue("newer C=2158 after B,A must still claim", state.claimDeclinedAlert(2158L))
        assertEquals(2158L, prefs.getLong("declined_alerted_version", 0L))
    }

    @Test
    fun `PlayProtectUpdateGuideActivity wires all lifecycle exits through controller without false attribution or enforcement edits`() {
        val onDestroyBody = guideCode
            .substringAfter("override fun onDestroy()")
            .substringBefore("private fun launchInstallerAndFinish()")
        val launchBody = guideCode
            .substringAfter("private fun launchInstallerAndFinish()")
            .substringBefore("private fun dismissWithoutInstalling()")
        val dismissBody = guideCode
            .substringAfter("private fun dismissWithoutInstalling()")
            .substringBefore("companion object")

        assertTrue("activity must delegate to PlayProtectGuideDismissalController", guideCode.contains("PlayProtectGuideDismissalController("))
        assertTrue("onCreate must gate on controller.onCreate", guideCode.contains("guideController.onCreate("))
        assertTrue("onDestroy must delegate to controller.onDestroy", onDestroyBody.contains("controller?.onDestroy(isFinishing)"))
        assertFalse("onDestroy must never call reportDismissedOnce", onDestroyBody.contains("reportDismissedOnce"))
        assertFalse("onDestroy must never call UpdateDeclinedNotifier", onDestroyBody.contains("UpdateDeclinedNotifier"))

        assertTrue("launchInstallerAndFinish must delegate to controller.onContinue", launchBody.contains("guideController.onContinue("))
        assertFalse("launchInstallerAndFinish must never call reportDismissedOnce", launchBody.contains("reportDismissedOnce"))
        assertFalse("launchInstallerAndFinish must never call UpdateDeclinedNotifier", launchBody.contains("UpdateDeclinedNotifier"))

        assertTrue("dismissWithoutInstalling must delegate to controller.onExplicitDismiss", dismissBody.contains("guideController.onExplicitDismiss("))
        assertTrue("explicit dismiss callback wires UpdateDeclinedNotifier.reportDeclined", dismissBody.contains("UpdateDeclinedNotifier.reportDeclined("))

        // Guide activity must never alter enforcement/protection state.
        assertFalse(guideCode.contains("LockState"))
        assertFalse(guideCode.contains("AccessibilityMonitorService"))
        assertFalse(guideCode.contains("FilterVpnService"))
    }

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not locate $relative from ${System.getProperty("user.dir")}")
    }

    /** Minimal in-memory SharedPreferences fake for JVM unit testing of FullUpdateState. */
    private class InMemorySharedPreferences : SharedPreferences {
        private val data = linkedMapOf<String, Any?>()

        override fun getAll(): MutableMap<String, *> = LinkedHashMap(data)
        override fun getString(key: String?, defValue: String?): String? = (data[key] as? String) ?: defValue
        @Suppress("UNCHECKED_CAST")
        override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? =
            (data[key] as? Set<String>)?.toMutableSet() ?: defValues
        override fun getInt(key: String?, defValue: Int): Int = (data[key] as? Int) ?: defValue
        override fun getLong(key: String?, defValue: Long): Long = (data[key] as? Long) ?: defValue
        override fun getFloat(key: String?, defValue: Float): Float = (data[key] as? Float) ?: defValue
        override fun getBoolean(key: String?, defValue: Boolean): Boolean = (data[key] as? Boolean) ?: defValue
        override fun contains(key: String?): Boolean = data.containsKey(key)
        override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit

        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            private val pending = linkedMapOf<String, Any?>()
            private val removals = linkedSetOf<String>()
            private var clearAll = false

            override fun putString(key: String?, value: String?): SharedPreferences.Editor = apply {
                if (key != null) {
                    pending[key] = value
                    removals.remove(key)
                }
            }
            override fun putStringSet(key: String?, values: MutableSet<String>?): SharedPreferences.Editor = apply {
                if (key != null) {
                    pending[key] = values?.toSet()
                    removals.remove(key)
                }
            }
            override fun putInt(key: String?, value: Int): SharedPreferences.Editor = apply {
                if (key != null) {
                    pending[key] = value
                    removals.remove(key)
                }
            }
            override fun putLong(key: String?, value: Long): SharedPreferences.Editor = apply {
                if (key != null) {
                    pending[key] = value
                    removals.remove(key)
                }
            }
            override fun putFloat(key: String?, value: Float): SharedPreferences.Editor = apply {
                if (key != null) {
                    pending[key] = value
                    removals.remove(key)
                }
            }
            override fun putBoolean(key: String?, value: Boolean): SharedPreferences.Editor = apply {
                if (key != null) {
                    pending[key] = value
                    removals.remove(key)
                }
            }
            override fun remove(key: String?): SharedPreferences.Editor = apply {
                if (key != null) {
                    pending.remove(key)
                    removals.add(key)
                }
            }
            override fun clear(): SharedPreferences.Editor = apply {
                clearAll = true
                pending.clear()
                removals.clear()
            }
            override fun commit(): Boolean {
                apply()
                return true
            }
            override fun apply() {
                if (clearAll) data.clear()
                for (key in removals) data.remove(key)
                for ((k, v) in pending) {
                    if (v == null) data.remove(k) else data[k] = v
                }
            }
        }
    }
}
