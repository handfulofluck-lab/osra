package com.familyshield.agent.setup

import java.io.File
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Issue #1636.
 *
 * Covers:
 * - All 9 original `#1639` diagnostic detector rows (case A PowerKeeper attestation stays quiet,
 *   case B dedupe, unreadable inputs -> UNKNOWN with zero writes).
 * - Child-phone notice policy (`BatteryExemptionWatch.evaluateNotice`) and real watchdog
 *   [BatteryExemptionWatchdog.checkInternal]:
 *   - Upgrade row (Codex 7569972374): a drop already logged on `#1639` (`alreadyLogged = true`)
 *     still delivers ONE notice after upgrade, and retries/reboots do not deliver a second.
 *   - Persist-before-emit (Codex 7567145207): a failed write of `battery_drop_notice_delivered`
 *     never posts the notification.
 *   - Recovery + fresh drop: `HELD` clears both flags and cancels the notification; a later drop
 *     notifies afresh.
 *   - Overlapping boot + replace calls under the real `Mutex` deliver exactly one notice.
 *   - Setup (`allowNotify = false`) records a positive baseline and cancels active notices without
 *     popping a redundant notification inside setup.
 *   - Source wiring contracts for `BootReceiver`, `PackageReplacedReceiver`,
 *     `BatteryExemptionRecheckWorker` (no `NetworkType.CONNECTED` constraint), `UsageReporter`,
 *     `PairingActivity`, and `AgentSettings.clearPairing`.
 *
 * Fail-first mutants caught by this suite:
 * - M-1636-1: gate `evaluateNotice` on `alreadyLogged` instead of `noticeDelivered` ->
 *   `upgradeFromDiagnosticBuildDeliversOneNoticeThenSuppresses` fails.
 * - M-1636-2: emit notification before persisting `setBatteryDropNoticeDelivered()` succeeds ->
 *   `persistBeforeEmitSuppressesNotificationWhenWriteFails` fails.
 * - M-1636-3: remove `BatteryExemptionRecheckWorker.schedulePostUpdate` from
 *   `PackageReplacedReceiver` -> `sourceWiringPinsReceiversWorkerHealthBaselineAndClearPairing` fails.
 */
class BatteryExemptionWatchTest {

    private class FakeStore(
        var observed: Boolean = false,
        var logged: Boolean = false,
        var noticeDelivered: Boolean = false,
        var paired: Boolean = true,
        var failReadObserved: Boolean = false,
        var failReadLogged: Boolean = false,
        var failReadNoticeDelivered: Boolean = false,
        var failReadPaired: Boolean = false,
        var failWriteNoticeDelivered: Boolean = false,
        val onBeforeWriteNoticeDelivered: (suspend () -> Unit)? = null,
    ) : BatteryExemptionStore {
        var writesObserved = 0
        var writesLogged = 0
        var clearsLogged = 0
        var writesNoticeDelivered = 0
        var clearsNoticeDelivered = 0

        override suspend fun batteryExemptObserved(): Boolean {
            if (failReadObserved) error("read observed failed")
            return observed
        }

        override suspend fun setBatteryExemptObserved() {
            observed = true
            writesObserved++
        }

        override suspend fun batteryDropLogged(): Boolean {
            if (failReadLogged) error("read logged failed")
            return logged
        }

        override suspend fun setBatteryDropLogged() {
            logged = true
            writesLogged++
        }

        override suspend fun clearBatteryDropLogged() {
            logged = false
            clearsLogged++
        }

        override suspend fun batteryDropNoticeDelivered(): Boolean {
            if (failReadNoticeDelivered) error("read noticeDelivered failed")
            return noticeDelivered
        }

        override suspend fun setBatteryDropNoticeDelivered() {
            onBeforeWriteNoticeDelivered?.invoke()
            if (failWriteNoticeDelivered) error("write noticeDelivered failed")
            noticeDelivered = true
            writesNoticeDelivered++
        }

        override suspend fun clearBatteryDropNoticeDelivered() {
            noticeDelivered = false
            clearsNoticeDelivered++
        }

        override suspend fun isPaired(): Boolean {
            if (failReadPaired) error("read paired failed")
            return paired
        }
    }

    // --- Original #1639 diagnostic detector rows ---

    @Test
    fun heldWhenAndroidStillReportsTheExemption() {
        assertEquals(
            BatteryExemptionVerdict.HELD,
            BatteryExemptionWatch.evaluate(observedExemptBefore = false, androidExemptNow = true, alreadyLogged = false),
        )
    }

    @Test
    fun powerKeeperAttestedFamilyStaysQuiet() {
        // Case A: on MIUI a valid parent-attested grant is `isIgnoringBatteryOptimizations == false`, so a
        // family that never produced an Android observation must never be told the exemption dropped.
        assertEquals(
            BatteryExemptionVerdict.UNCONFIRMED,
            BatteryExemptionWatch.evaluate(observedExemptBefore = false, androidExemptNow = false, alreadyLogged = false),
        )
        assertEquals(
            BatteryExemptionNoticeAction.SUPPRESS,
            BatteryExemptionWatch.evaluateNotice(
                observedExemptBefore = false,
                androidExemptNow = false,
                noticeDelivered = false,
                isPaired = true,
            ),
        )
    }

    @Test
    fun aRecordedObservationFollowedByFalseReportsTheDrop() {
        // Case B, first event.
        assertEquals(
            BatteryExemptionVerdict.DROPPED,
            BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = false, alreadyLogged = false),
        )
    }

    @Test
    fun aSecondEventDoesNotLogTwice() {
        // Case B, the other receiver in the same minute: the drop is already on record.
        assertEquals(
            BatteryExemptionVerdict.ALREADY_LOGGED,
            BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = false, alreadyLogged = true),
        )
    }

    @Test
    fun anUnreadableStatusKeepsTheQuestionOpenAndChangesNothing() {
        // Codex, #1639 readback: a `PowerManager` throw is not a lost exemption. The verdict must not become
        // DROPPED, and neither stored flag may move — otherwise a broken read consumes the one report the real
        // drop would need.
        val verdict = BatteryExemptionWatch.evaluate(
            observedExemptBefore = true,
            androidExemptNow = null,
            alreadyLogged = false,
        )
        assertEquals(BatteryExemptionVerdict.UNKNOWN, verdict)
        assertFalse(BatteryExemptionWatch.authorizesWrites(verdict))
        assertFalse(BatteryExemptionWatch.marksDropLogged(verdict))
    }

    @Test
    fun anUnreadableBaselineOrFlagAlsoKeepsTheQuestionOpen() {
        // Codex, #1639 readback: the same collapse to `false` happened at the stored-flag reads. An unreadable
        // baseline or reporting flag must not fabricate a drop either.
        assertEquals(
            BatteryExemptionVerdict.UNKNOWN,
            BatteryExemptionWatch.evaluate(observedExemptBefore = null, androidExemptNow = false, alreadyLogged = false),
        )
        assertEquals(
            BatteryExemptionVerdict.UNKNOWN,
            BatteryExemptionWatch.evaluate(observedExemptBefore = true, androidExemptNow = false, alreadyLogged = null),
        )
    }

    @Test
    fun onlyAFullyKnownHeldVerdictMayWriteTheStoredFlags() {
        // A false read is also the signature of a valid MIUI grant, and an unknown read is not evidence either.
        // The fourth readback case: Android true beside an unreadable flag is UNKNOWN, and UNKNOWN must not write.
        assertTrue(BatteryExemptionWatch.authorizesWrites(BatteryExemptionVerdict.HELD))
        for (v in listOf(
            BatteryExemptionVerdict.DROPPED,
            BatteryExemptionVerdict.ALREADY_LOGGED,
            BatteryExemptionVerdict.UNCONFIRMED,
            BatteryExemptionVerdict.UNKNOWN,
        )) {
            assertFalse(v.name, BatteryExemptionWatch.authorizesWrites(v))
        }
        assertEquals(
            BatteryExemptionVerdict.UNKNOWN,
            BatteryExemptionWatch.evaluate(observedExemptBefore = false, androidExemptNow = true, alreadyLogged = null),
        )
    }

    @Test
    fun theLoggedFlagIsSetOnlyByTheDropItself() {
        assertTrue(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.DROPPED))
        assertFalse(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.HELD))
        assertFalse(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.UNCONFIRMED))
        assertFalse(BatteryExemptionWatch.marksDropLogged(BatteryExemptionVerdict.ALREADY_LOGGED))
    }

    @Test
    fun theLogLineCarriesTheVerdictAndTheEvent() {
        // Both receivers write the same tag and shape, so one grep finds either event in a capture.
        assertEquals(
            "battery_exemption verdict=dropped reason=package_replaced",
            BatteryExemptionWatch.logLine(BatteryExemptionVerdict.DROPPED, BatteryExemptionWatchdog.REASON_PACKAGE_REPLACED),
        )
    }

    // --- #1636 MIUI child-phone notice & baseline rows ---

    @Test
    fun upgradeFromDiagnosticBuildDeliversOneNoticeThenSuppresses() = runBlocking {
        // Codex (#1636, 7569972374): phone logged a drop on `#1639` (`logged = true`), then upgraded
        // to the notice build (`noticeDelivered = false`). First check delivers ONE notice; a retry
        // or second boot delivers NONE.
        val store = FakeStore(observed = true, logged = true, noticeDelivered = false, paired = true)
        var notices = 0
        var cancels = 0

        val first = BatteryExemptionWatchdog.checkInternal(
            store = store,
            reason = BatteryExemptionWatchdog.REASON_PACKAGE_REPLACED,
            readAndroidExempt = { false },
            onNotify = { notices++ },
            onCancelNotice = { cancels++ },
            log = {},
        )
        assertEquals(BatteryExemptionVerdict.ALREADY_LOGGED, first.verdict)
        assertEquals(BatteryExemptionNoticeAction.NOTIFY, first.noticeAction)
        assertEquals(1, notices)
        assertEquals(0, cancels)
        assertTrue(store.noticeDelivered)

        // Retry / restart produces no second notice.
        val second = BatteryExemptionWatchdog.checkInternal(
            store = store,
            reason = BatteryExemptionWatchdog.REASON_BOOT,
            readAndroidExempt = { false },
            onNotify = { notices++ },
            onCancelNotice = { cancels++ },
            log = {},
        )
        assertEquals(BatteryExemptionVerdict.ALREADY_LOGGED, second.verdict)
        assertEquals(BatteryExemptionNoticeAction.SUPPRESS, second.noticeAction)
        assertEquals(1, notices)
    }

    @Test
    fun recoveryClearsSuppressionCancelsNoticeAndAllowsNextDrop() = runBlocking {
        val store = FakeStore(observed = true, logged = true, noticeDelivered = true, paired = true)
        var notices = 0
        var cancels = 0

        // Parent restores "No restrictions" -> HELD / CLEAR cancels active notice and clears flags.
        val recovered = BatteryExemptionWatchdog.checkInternal(
            store = store,
            reason = BatteryExemptionWatchdog.REASON_SETUP,
            allowNotify = false,
            readAndroidExempt = { true },
            onNotify = { notices++ },
            onCancelNotice = { cancels++ },
            log = {},
        )
        assertEquals(BatteryExemptionVerdict.HELD, recovered.verdict)
        assertEquals(BatteryExemptionNoticeAction.CLEAR, recovered.noticeAction)
        assertFalse(store.logged)
        assertFalse(store.noticeDelivered)
        assertEquals(0, notices)
        assertEquals(1, cancels)

        // Next MIUI update drops exemption again -> fresh DROPPED / NOTIFY.
        val droppedAgain = BatteryExemptionWatchdog.checkInternal(
            store = store,
            reason = BatteryExemptionWatchdog.REASON_POST_UPDATE_SETTLED,
            readAndroidExempt = { false },
            onNotify = { notices++ },
            onCancelNotice = { cancels++ },
            log = {},
        )
        assertEquals(BatteryExemptionVerdict.DROPPED, droppedAgain.verdict)
        assertEquals(BatteryExemptionNoticeAction.NOTIFY, droppedAgain.noticeAction)
        assertEquals(1, notices)
    }

    @Test
    fun persistBeforeEmitSuppressesNotificationWhenWriteFails() = runBlocking {
        // Codex (#1636, 7567145207): write must succeed before posting the notification.
        val store = FakeStore(
            observed = true,
            logged = false,
            noticeDelivered = false,
            paired = true,
            failWriteNoticeDelivered = true,
        )
        var notices = 0

        val res = BatteryExemptionWatchdog.checkInternal(
            store = store,
            reason = BatteryExemptionWatchdog.REASON_BOOT,
            readAndroidExempt = { false },
            onNotify = { notices++ },
            onCancelNotice = {},
            log = {},
        )
        assertEquals(BatteryExemptionNoticeAction.NOTIFY, res.noticeAction)
        assertEquals(0, notices)
        assertFalse(store.noticeDelivered)
    }

    @Test
    fun unpairedPhoneAndUnreadableInputsNeverNotifyOrClear() = runBlocking {
        val unpaired = FakeStore(observed = true, logged = false, noticeDelivered = false, paired = false)
        var notices = 0
        val unpairedRes = BatteryExemptionWatchdog.checkInternal(
            store = unpaired,
            reason = BatteryExemptionWatchdog.REASON_BOOT,
            readAndroidExempt = { false },
            onNotify = { notices++ },
            onCancelNotice = {},
            log = {},
        )
        assertEquals(BatteryExemptionNoticeAction.SUPPRESS, unpairedRes.noticeAction)
        assertEquals(0, notices)
        assertFalse(unpaired.noticeDelivered)

        // Unreadable notice flag beside androidExemptNow = true -> UNKNOWN, zero cancel/clear writes.
        val unreadable = FakeStore(
            observed = true,
            logged = false,
            noticeDelivered = true,
            paired = true,
            failReadNoticeDelivered = true,
        )
        var cancels = 0
        val unknownRes = BatteryExemptionWatchdog.checkInternal(
            store = unreadable,
            reason = BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE,
            readAndroidExempt = { true },
            onNotify = { notices++ },
            onCancelNotice = { cancels++ },
            log = {},
        )
        assertEquals(BatteryExemptionNoticeAction.UNKNOWN, unknownRes.noticeAction)
        assertEquals(0, unreadable.clearsNoticeDelivered)
        assertEquals(0, cancels)
    }

    @Test
    fun overlappingBootAndReplaceCallsDeliverExactlyOneNotice() = runBlocking {
        val enteredWrite = CompletableDeferred<Unit>()
        val releaseWrite = CompletableDeferred<Unit>()
        var calls = 0
        val store = FakeStore(
            observed = true,
            logged = false,
            noticeDelivered = false,
            paired = true,
            onBeforeWriteNoticeDelivered = {
                calls++
                if (calls == 1) {
                    enteredWrite.complete(Unit)
                    releaseWrite.await()
                }
            },
        )
        var notices = 0

        val job1 = async {
            BatteryExemptionWatchdog.checkInternal(
                store = store,
                reason = BatteryExemptionWatchdog.REASON_BOOT,
                readAndroidExempt = { false },
                onNotify = { notices++ },
                onCancelNotice = {},
                log = {},
            )
        }
        enteredWrite.await()
        val job2 = async {
            BatteryExemptionWatchdog.checkInternal(
                store = store,
                reason = BatteryExemptionWatchdog.REASON_PACKAGE_REPLACED,
                readAndroidExempt = { false },
                onNotify = { notices++ },
                onCancelNotice = {},
                log = {},
            )
        }
        releaseWrite.complete(Unit)
        val r1 = job1.await()
        val r2 = job2.await()

        assertEquals(1, notices)
        assertEquals(1, store.writesNoticeDelivered)
        assertEquals(
            setOf(BatteryExemptionNoticeAction.NOTIFY, BatteryExemptionNoticeAction.SUPPRESS),
            setOf(r1.noticeAction, r2.noticeAction),
        )
    }

    @Test
    fun setupAndHealthSampleRecordPositiveBaselineWithoutRedundantSetupNotice() = runBlocking {
        val store = FakeStore(observed = false, logged = false, noticeDelivered = false, paired = true)
        var notices = 0

        val healthRes = BatteryExemptionWatchdog.checkInternal(
            store = store,
            reason = BatteryExemptionWatchdog.REASON_HEALTH_SAMPLE,
            readAndroidExempt = { true },
            onNotify = { notices++ },
            onCancelNotice = {},
            log = {},
        )
        assertEquals(BatteryExemptionVerdict.HELD, healthRes.verdict)
        assertTrue(store.observed)
        assertEquals(0, notices)

        // Setup screen sees drop while user is already in PairingActivity (`allowNotify = false`).
        val setupDrop = BatteryExemptionWatchdog.checkInternal(
            store = store,
            reason = BatteryExemptionWatchdog.REASON_SETUP,
            allowNotify = false,
            readAndroidExempt = { false },
            onNotify = { notices++ },
            onCancelNotice = {},
            log = {},
        )
        assertEquals(BatteryExemptionVerdict.DROPPED, setupDrop.verdict)
        assertEquals(0, notices)
        assertFalse(store.noticeDelivered)
    }

    @Test
    fun sourceWiringPinsReceiversWorkerHealthBaselineAndClearPairing() {
        val mainRoot = listOf(
            File("app/src/main/java/com/familyshield/agent"),
            File("src/main/java/com/familyshield/agent"),
        ).first { it.isDirectory }

        val bootSrc = File(mainRoot, "receivers/BootReceiver.kt").readText()
        assertTrue(bootSrc.contains("BatteryExemptionWatchdog.checkAndNotify"))
        assertTrue(bootSrc.contains("REASON_BOOT"))
        assertTrue(bootSrc.contains("reportCapabilitiesIfChanged"))

        val replacedSrc = File(mainRoot, "receivers/PackageReplacedReceiver.kt").readText()
        assertTrue(replacedSrc.contains("BatteryExemptionWatchdog.checkAndNotify"))
        assertTrue(replacedSrc.contains("REASON_PACKAGE_REPLACED"))
        assertTrue(replacedSrc.contains("BatteryExemptionRecheckWorker.schedulePostUpdate"))
        assertTrue(replacedSrc.contains("reportCapabilitiesIfChanged"))

        val workerSrc = File(mainRoot, "setup/BatteryExemptionRecheckWorker.kt").readText()
        assertTrue(workerSrc.contains("REASON_POST_UPDATE_SETTLED"))
        assertFalse(
            "BatteryExemptionRecheckWorker must not require NetworkType.CONNECTED (#1658)",
            workerSrc.contains("NetworkType.CONNECTED"),
        )

        val usageSrc = File(mainRoot, "telemetry/UsageReporter.kt").readText()
        assertTrue(usageSrc.contains("BatteryExemptionWatchdog.checkAndNotify"))
        assertTrue(usageSrc.contains("REASON_HEALTH_SAMPLE"))

        val pairingSrc = File(mainRoot, "setup/PairingActivity.kt").readText()
        assertTrue(pairingSrc.contains("EXTRA_OPEN_BATTERY_STEP"))
        assertTrue(pairingSrc.contains("REASON_SETUP"))
        assertTrue(pairingSrc.contains("allowNotify = false"))

        val settingsSrc = File(mainRoot, "data/AgentSettings.kt").readText()
        assertTrue(settingsSrc.contains("KEY_BATTERY_DROP_NOTICE_DELIVERED"))
        assertTrue(settingsSrc.contains("BatteryExemptionNotifier.cancel(context)"))
    }
}
