package com.familyshield.agent.security

import com.familyshield.agent.security.E06ShadeDiagnostics.E06FailureClassifier
import com.familyshield.agent.security.E06ShadeDiagnostics.E06FailureSummary
import com.familyshield.agent.security.E06ShadeDiagnostics.E06Outcome
import com.familyshield.agent.security.E06ShadeDiagnostics.FocusClass
import com.familyshield.agent.security.E06ShadeDiagnostics.HeadTailTraceBuffer
import com.familyshield.agent.security.E06ShadeDiagnostics.PanelCheckResult
import com.familyshield.agent.security.E06ShadeDiagnostics.PostCallTimelineClass
import com.familyshield.agent.security.E06ShadeDiagnostics.PostPackageBucket
import com.familyshield.agent.security.E06ShadeDiagnostics.ShadeTraceRecord
import com.familyshield.agent.security.E06ShadeDiagnostics.TraceSlot
import com.familyshield.agent.security.E06ShadeDiagnostics.TraceSnapshot
import com.familyshield.agent.security.E06ShadeDiagnostics.TraceState
import com.familyshield.agent.security.E06ShadeDiagnostics.WindowFocusBucket
import java.io.File
import java.util.zip.CRC32
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #741 AL01 E06 / osra-security#161 offline test-only diagnostic controls.
 *
 * Mutants stated beside each test per AGENTS.md §3:
 * - M-PRIV-1: interpolate raw `currentPackageName`, `focusDump`, or `visibleDump` into
 *   [E06FailureClassifier.formatDiagnosticLine] -> canary taint test and closed-grammar test fail RED.
 * - M-EXC-1: catch and emit `t.message` instead of mapping supplier exceptions to `UNKNOWN`/`null` ->
 *   exception-safety negative control fails RED.
 * - M-AMB-1: classify `dismissReturned == false && postCallHasDismissAction15 == false` as
 *   "absent throughout" instead of [PostCallTimelineClass.UNKNOWN] -> two-pre-call-states control fails RED.
 * - M-HEAD-1: reduce [HeadTailTraceBuffer] `maxHead` from 8 to 1 -> opening transition control fails RED.
 * - M-REL-1: omit `BuildConfig.DEBUG` guard on E06 trace hooks -> release-isolation audit fails RED.
 * - M-FRAME-LEN: raise line length over 512 bytes or ignore `maxBytes` in [E06ShadeDiagnostics.allLinesWithinByteLimit] ->
 *   worst-case cap test and separate limit-minus-1 parameterized check fail RED.
 * - M-FRAME-CRC: change CRC32 input framing (e.g. drop `role=` prefix or add trailing LF) ->
 *   deterministic CRC32 golden test fails RED.
 */
class E06ShadeDiagnosticsTest {

    private val ownPkg = "com.osratech.child"

    private val closedFrameHeaderGrammar = Regex(
        """^AL01_E06_DIAG v=1 run=([0-9a-f]{32}|none) part=0/([1-9]|1[0-9]|2[0-5]) """ +
            """outcome=(PASS|FAIL) """ +
            """openRequested=(true|false) elapsedMs=\d+ """ +
            """traceState=(SERVICE_UNBOUND|NO_SERVICE_EVENT|EVENTS) """ +
            """timeline=(UNKNOWN|DISMISS_ACCEPTED_UNCONFIRMED_FOCUS|DISMISS_REFUSED_POST_PRESENT) """ +
            """postPkg=(OWN_APP|SYSTEMUI|OTHER|UNKNOWN) """ +
            """focus=(LOCK_ACTIVITY|SYSTEMUI_SHADE|SYSTEMUI_OTHER|OTHER_APP|UNKNOWN) """ +
            """focusedAppIsLock=(true|false|null) """ +
            """shadeVisibleInWm=(true|false|null) """ +
            """lockIsShowing=(true|false) lockStateActive=(true|false) """ +
            """serviceRunning=(true|false) keyguardLocked=(true|false|null) """ +
            """headCount=[0-8] droppedMiddle=\d+ tailCount=(0|[1-9]|1[0-6]) """ +
            """total=\d+ crc=[0-9a-f]{8}$""",
    )

    private val closedFrameRecordPrefixGrammar = Regex(
        """^AL01_E06_DIAG v=1 run=([0-9a-f]{32}|none) part=([1-9]|1[0-9]|2[0-4])/([2-9]|1[0-9]|2[0-5]) """ +
            """role=(H[1-8]|T([1-9]|1[0-6])) (?<record>.+)$""",
    )

    private val closedDiagnosticGrammar = Regex(
        """^AL01_E06_DIAG outcome=(PASS|FAIL) """ +
            """openRequested=(true|false) elapsedMs=\d+ """ +
            """traceState=(SERVICE_UNBOUND|NO_SERVICE_EVENT|EVENTS) """ +
            """timeline=(UNKNOWN|DISMISS_ACCEPTED_UNCONFIRMED_FOCUS|DISMISS_REFUSED_POST_PRESENT) """ +
            """postPkg=(OWN_APP|SYSTEMUI|OTHER|UNKNOWN) """ +
            """focus=(LOCK_ACTIVITY|SYSTEMUI_SHADE|SYSTEMUI_OTHER|OTHER_APP|UNKNOWN) """ +
            """focusedAppIsLock=(true|false|null) """ +
            """shadeVisibleInWm=(true|false|null) """ +
            """lockIsShowing=(true|false) lockStateActive=(true|false) """ +
            """serviceRunning=(true|false) keyguardLocked=(true|false|null) """ +
            """headCount=\d+ droppedMiddle=\d+ tailCount=\d+ """ +
            """timeline=(UNKNOWN|DISMISS_ACCEPTED_UNCONFIRMED_FOCUS|DISMISS_REFUSED_POST_PRESENT) """ +
            """total=\d+ headCount=\d+ droppedMiddle=\d+ tailCount=\d+ """ +
            """head=\[[^\[\]]*] tail=\[[^\[\]]*]$""",
    )

    private val closedRecordGrammar = Regex(
        """^t=\d+ seq=\d+ """ +
            """slot=(LOCK_FOCUS_LOST|TRIGGER_WINDOW_STATE|TRIGGER_RING_END|PULSE_STATE|PULSE_CONTENT|PULSE_LATE|PULSE_TAIL|PULSE_FINAL|FOLLOWUP|RESYNC_EXPAND|RESYNC_DISMISS|PANEL_COLLAPSE|HOME_FALLBACK|LAUNCHER_SEEN|LOCK_FOCUS_REGAINED) """ +
            """locked=(true|false) ringing=(true|false)""" +
            """( dismissReturned=(true|false))?""" +
            """( postCallHasAction15=(true|false))?""" +
            """( expandReturned=(true|false))?""" +
            """( homeReturned=(true|false))?""" +
            """( postCallFocus=(OWN_APP|SYSTEMUI_SYSTEM|OTHER_APP|OTHER_SYSTEM|UNREADABLE))?""" +
            """( panel=(NO_WINDOW|NO_ROOT|NOT_SHADE|NO_MARKER|NOT_TARGET|COLLAPSED|REFUSED)( offers=(true|false))?( areaPct=\d+)?( scanned=\d+)? ids=\d+(\+\d+)*)?$""",
    )

    @Test
    fun `negative control - adversarial canary strings never reach formatted diagnostic output`() {
        val canaries = listOf(
            "CANARY_PKG_9481",
            "CANARY_WIN_TITLE",
            "CANARY_APP_SECRET",
            "CANARY_VISIBLE_WHATSAPP",
            "CANARY_NOTIFICATION_BODY",
            "com.victim.privatechat",
            "SecretSubject",
        )
        val buffer = HeadTailTraceBuffer()
        buffer.record(
            elapsedMs = 15L,
            slot = TraceSlot.TRIGGER_WINDOW_STATE,
            locked = true,
            ringing = false,
            dismissReturned = false,
            postCallHasDismissAction15 = false,
            postCallFocusClass = E06ShadeDiagnostics.classifyFocusClass(
                windowPresent = true,
                isSystemWindow = true,
                rootPackage = "com.victim.privatechat.CANARY_PKG_9481",
                ownPackage = ownPkg,
            ),
        )
        val snapshot = buffer.snapshot()
        val summary = E06FailureClassifier.classifySafe(
            ownPackage = ownPkg,
            openRequested = true,
            elapsedMs = 8_038L,
            serviceBound = true,
            traceSnapshot = snapshot,
            currentPackageSupplier = { "com.victim.privatechat.CANARY_PKG_9481" },
            focusDumpSupplier = {
                "mCurrentFocus=Window{123 u0 com.android.systemui/NotificationShade CANARY_WIN_TITLE}\n" +
                    "mFocusedApp=ActivityRecord{456 u0 com.victim.privatechat/SecretSubject CANARY_APP_SECRET}"
            },
            visibleDumpSupplier = {
                "Window #0 Window{789 u0 com.whatsapp/Chat CANARY_VISIBLE_WHATSAPP}\n" +
                    "Window #1 Window{abc u0 com.android.systemui/NotificationShade CANARY_NOTIFICATION_BODY}"
            },
            lockIsShowing = true,
            lockStateActive = true,
            serviceRunning = true,
            keyguardLockedSupplier = { false },
        )

        assertEquals(PostPackageBucket.OTHER, summary.postPkgBucket)
        assertEquals(WindowFocusBucket.SYSTEMUI_SHADE, summary.focusBucket)
        assertEquals(false, summary.focusedAppIsLock)
        assertEquals(true, summary.shadeVisibleInWm)

        // Mutant M-PRIV-1: interpolating raw focusDump/visibleDump/postPkg leaks canaries here.
        val formatted = E06FailureClassifier.formatDiagnosticLine(E06Outcome.FAIL, summary, snapshot)
        for (canary in canaries) {
            assertFalse("canary leaked into diagnostic output: $canary", formatted.contains(canary))
        }
        assertTrue("output must satisfy closed grammar: $formatted", closedDiagnosticGrammar.matches(formatted))
        for (rec in snapshot.head + snapshot.tail) {
            assertTrue("record must satisfy closed grammar: ${rec.format()}", closedRecordGrammar.matches(rec.format()))
        }
    }

    @Test
    fun `negative control - supplier exceptions map to UNKNOWN and never leak exception text`() {
        val canaryThrowableMarker = "canary-throw-marker"
        val summary = E06FailureClassifier.classifySafe(
            ownPackage = ownPkg,
            openRequested = true,
            elapsedMs = 100L,
            serviceBound = false,
            traceSnapshot = null,
            currentPackageSupplier = { throw IllegalStateException("pkg:$canaryThrowableMarker") },
            focusDumpSupplier = { throw RuntimeException("focus:$canaryThrowableMarker") },
            visibleDumpSupplier = { throw SecurityException("visible:$canaryThrowableMarker") },
            lockIsShowing = true,
            lockStateActive = true,
            serviceRunning = true,
            keyguardLockedSupplier = { throw UnsupportedOperationException("kg:$canaryThrowableMarker") },
        )

        assertEquals(TraceState.SERVICE_UNBOUND, summary.traceState)
        assertEquals(PostCallTimelineClass.UNKNOWN, summary.timelineClass)
        assertEquals(PostPackageBucket.UNKNOWN, summary.postPkgBucket)
        assertEquals(WindowFocusBucket.UNKNOWN, summary.focusBucket)
        assertNull(summary.focusedAppIsLock)
        assertNull(summary.shadeVisibleInWm)
        assertNull(summary.keyguardLocked)

        // Mutant M-EXC-1: emitting Throwable.message into summary/output leaks canaryThrowableMarker.
        val formatted = E06FailureClassifier.formatDiagnosticLine(E06Outcome.FAIL, summary, null)
        assertFalse(formatted.contains(canaryThrowableMarker))
        assertTrue(closedDiagnosticGrammar.matches(formatted))
    }

    @Test
    fun `ambiguity control - two distinct pre-call states produce identical post-call observations and classify UNKNOWN`() {
        // Pre-call state A: action 15 was already absent before performGlobalAction(15), and remained absent after.
        val absentThroughout = HeadTailTraceBuffer().apply {
            record(
                elapsedMs = 10L,
                slot = TraceSlot.TRIGGER_WINDOW_STATE,
                locked = true,
                ringing = false,
                dismissReturned = false,
                postCallHasDismissAction15 = false,
                postCallFocusClass = FocusClass.SYSTEMUI_SYSTEM,
            )
        }.snapshot()

        // Pre-call state B: action 15 was registered before the call, disappeared during the interval,
        // so dismiss returned false and the post-call read also observed action 15 absent.
        val disappearedDuringCall = HeadTailTraceBuffer().apply {
            record(
                elapsedMs = 10L,
                slot = TraceSlot.TRIGGER_WINDOW_STATE,
                locked = true,
                ringing = false,
                dismissReturned = false,
                postCallHasDismissAction15 = false,
                postCallFocusClass = FocusClass.SYSTEMUI_SYSTEM,
            )
        }.snapshot()

        // Both distinct pre-call worlds yield identical post-call observations and MUST classify UNKNOWN.
        // Mutant M-AMB-1: labeling this pair as "ABSENT_THROUGHOUT" fails here.
        assertEquals(absentThroughout, disappearedDuringCall)
        assertEquals(PostCallTimelineClass.UNKNOWN, absentThroughout.timelineClass)
        assertEquals(PostCallTimelineClass.UNKNOWN, disappearedDuringCall.timelineClass)
        assertTrue(absentThroughout.format().contains("postCallHasAction15=false"))
        assertTrue(absentThroughout.format().contains("postCallFocus=SYSTEMUI_SYSTEM"))
    }

    @Test
    fun `post-call timeline - accepted dismiss does not claim sustained focus restoration`() {
        val buffer = HeadTailTraceBuffer()
        buffer.record(
            elapsedMs = 12L,
            slot = TraceSlot.TRIGGER_WINDOW_STATE,
            locked = true,
            ringing = false,
            dismissReturned = true,
            postCallHasDismissAction15 = false,
            postCallFocusClass = FocusClass.SYSTEMUI_SYSTEM,
        )
        buffer.record(
            elapsedMs = 262L,
            slot = TraceSlot.PULSE_STATE,
            locked = true,
            ringing = false,
            dismissReturned = false,
            postCallHasDismissAction15 = false,
            postCallFocusClass = FocusClass.SYSTEMUI_SYSTEM,
        )
        val snap = buffer.snapshot()
        assertEquals(PostCallTimelineClass.DISMISS_ACCEPTED_UNCONFIRMED_FOCUS, snap.timelineClass)

        val refusedPresent = HeadTailTraceBuffer().apply {
            record(
                elapsedMs = 20L,
                slot = TraceSlot.TRIGGER_WINDOW_STATE,
                locked = true,
                ringing = false,
                dismissReturned = false,
                postCallHasDismissAction15 = true,
                postCallFocusClass = FocusClass.SYSTEMUI_SYSTEM,
            )
        }.snapshot()
        assertEquals(PostCallTimelineClass.DISMISS_REFUSED_POST_PRESENT, refusedPresent.timelineClass)
    }

    @Test
    fun `head-tail buffer preserves entire first transition without dropping early events`() {
        val buffer = HeadTailTraceBuffer(maxHead = 8, maxTail = 16)
        val openingSlots = listOf(
            TraceSlot.LOCK_FOCUS_LOST,
            TraceSlot.TRIGGER_WINDOW_STATE,
            TraceSlot.PULSE_STATE,
            TraceSlot.PULSE_CONTENT,
            TraceSlot.PULSE_LATE,
            TraceSlot.PULSE_TAIL,
            TraceSlot.PULSE_FINAL,
            TraceSlot.FOLLOWUP,
        )
        openingSlots.forEachIndexed { idx, slot ->
            buffer.record(
                elapsedMs = idx * 100L,
                slot = slot,
                locked = true,
                ringing = false,
                dismissReturned = if (slot == TraceSlot.LOCK_FOCUS_LOST) null else false,
                postCallHasDismissAction15 = if (slot == TraceSlot.LOCK_FOCUS_LOST) null else false,
                postCallFocusClass = FocusClass.SYSTEMUI_SYSTEM,
            )
        }
        for (i in 9..30) {
            buffer.record(
                elapsedMs = i * 250L,
                slot = if (i % 3 == 0) TraceSlot.RESYNC_DISMISS else TraceSlot.FOLLOWUP,
                locked = true,
                ringing = false,
                dismissReturned = false,
                postCallHasDismissAction15 = false,
                postCallFocusClass = FocusClass.SYSTEMUI_SYSTEM,
            )
        }
        val snap = buffer.snapshot()
        // Mutant M-HEAD-1: maxHead=1 drops TRIGGER_WINDOW_STATE/PULSE_STATE/PULSE_CONTENT and fails here.
        assertEquals(30, snap.totalRecorded)
        assertEquals(8, snap.head.size)
        assertEquals(openingSlots, snap.head.map { it.slot })
        assertEquals((1..8).toList(), snap.head.map { it.seq })
        assertEquals(6, snap.droppedMiddle)
        assertEquals(16, snap.tail.size)
        assertEquals((15..30).toList(), snap.tail.map { it.seq })

        buffer.reset()
        val afterReset = buffer.snapshot()
        assertEquals(0, afterReset.totalRecorded)
        assertTrue(afterReset.head.isEmpty())
        assertTrue(afterReset.tail.isEmpty())
        assertEquals(0, afterReset.droppedMiddle)
    }

    @Test
    fun `panel action ids are distinct sorted integers capped at 12 and satisfy closed grammar`() {
        val buffer = HeadTailTraceBuffer()
        val rec = buffer.record(
            elapsedMs = 4_200L,
            slot = TraceSlot.PANEL_COLLAPSE,
            locked = true,
            ringing = false,
            postCallFocusClass = FocusClass.SYSTEMUI_SYSTEM,
            panelResult = PanelCheckResult.NOT_TARGET,
            panelOffersCollapse = false,
            panelAreaPct = 100,
            panelScannedNodes = 2,
            panelActionIds = (30 downTo 1).toList() + listOf(4, 8, 4),
        )
        assertEquals((1..12).toList(), rec.panelActionIds)
        assertTrue(closedRecordGrammar.matches(rec.format()))
    }

    @Test
    fun `generation control - stale callback across disable and re-enable is rejected for earlier, equal, and later clocks`() {
        val buffer = HeadTailTraceBuffer()
        assertEquals(0L, buffer.currentGeneration())
        assertFalse(buffer.isEnabled())
        assertNull(
            buffer.recordIfGenerationMatches(
                expectedGeneration = 0L,
                nowElapsedMs = 90L,
                slot = TraceSlot.TRIGGER_WINDOW_STATE,
                locked = true,
                ringing = false,
                dismissReturned = false,
                postCallHasDismissAction15 = false,
            ),
        )
        assertEquals(0, buffer.snapshot().totalRecorded)

        // Session 1 starts at t=100; callback captures gen1 before IPC.
        val gen1 = buffer.enableAndReset(nowElapsedMs = 100L)
        assertTrue(gen1 > 0L)
        assertEquals(gen1, buffer.currentGeneration())

        // Session 1 disabled, then Session 2 re-enabled at t=120 with a strictly newer generation.
        buffer.disableAndReset()
        assertEquals(0L, buffer.currentGeneration())
        val gen2 = buffer.enableAndReset(nowElapsedMs = 120L)
        assertTrue("re-enable must mint a fresh generation", gen2 > gen1)

        // Deliver stale gen1 callbacks with earlier (110), equal (120), and later (135) clocks:
        // ALL must be rejected so Session 2's fresh buffer keeps 0 records.
        for (staleClock in listOf(110L, 120L, 135L)) {
            assertNull(
                "stale gen1 callback at t=$staleClock must be rejected after re-enable",
                buffer.recordIfGenerationMatches(
                    expectedGeneration = gen1,
                    nowElapsedMs = staleClock,
                    slot = TraceSlot.TRIGGER_WINDOW_STATE,
                    locked = true,
                    ringing = false,
                    dismissReturned = false,
                    postCallHasDismissAction15 = false,
                ),
            )
        }
        assertEquals(0, buffer.snapshot().totalRecorded)

        // Current gen2 callback at equal clock t=120 and later clock t=145 are accepted.
        val r1 = buffer.recordIfGenerationMatches(
            expectedGeneration = gen2,
            nowElapsedMs = 120L,
            slot = TraceSlot.LOCK_FOCUS_LOST,
            locked = true,
            ringing = false,
        )
        assertEquals(0L, r1?.elapsedMs)
        val r2 = buffer.recordIfGenerationMatches(
            expectedGeneration = gen2,
            nowElapsedMs = 145L,
            slot = TraceSlot.TRIGGER_WINDOW_STATE,
            locked = true,
            ringing = false,
            dismissReturned = false,
            postCallHasDismissAction15 = false,
        )
        assertEquals(25L, r2?.elapsedMs)
        assertEquals(2, buffer.snapshot().totalRecorded)

        buffer.disableAndReset()
        assertEquals(0L, buffer.currentGeneration())
        assertEquals(0, buffer.snapshot().totalRecorded)
        assertNull(
            buffer.recordIfGenerationMatches(
                expectedGeneration = gen2,
                nowElapsedMs = 200L,
                slot = TraceSlot.PULSE_LATE,
                locked = true,
                ringing = false,
                dismissReturned = false,
                postCallHasDismissAction15 = false,
            ),
        )
    }

    @Test
    fun `focus classification - package-only match reports OWN_APP and never claims LOCK_ACTIVITY`() {
        val ownFocus = E06ShadeDiagnostics.classifyFocusClass(
            windowPresent = true,
            isSystemWindow = false,
            rootPackage = "com.test",
            ownPackage = "com.test",
        )
        assertEquals(FocusClass.OWN_APP, ownFocus)
        assertFalse(FocusClass.values().any { it.name == "LOCK_ACTIVITY" })

        val rec = HeadTailTraceBuffer().record(
            elapsedMs = 5L,
            slot = TraceSlot.LOCK_FOCUS_LOST,
            locked = true,
            ringing = false,
            postCallFocusClass = ownFocus,
        )
        assertTrue(rec.format().contains("postCallFocus=OWN_APP"))
        assertTrue(closedRecordGrammar.matches(rec.format()))
    }

    @Test
    fun `component identity control - prefix-spoofed packages never match LOCK_ACTIVITY in mCurrentFocus or mFocusedApp`() {
        val testPkg = "com.test"
        val lockCls = "com.familyshield.agent.commands.LockActivity"
        val relLockCls = "com.test.LockActivity"

        // Prefix spoof: com.test.other/.LockActivity and com.test.other/fullClass must NOT match LOCK_ACTIVITY.
        assertEquals(
            WindowFocusBucket.OTHER_APP,
            E06FailureClassifier.classifyFocusFromWindowDump(
                "mCurrentFocus=Window{123 u0 com.test.other/.LockActivity}",
                testPkg,
                lockCls,
            ),
        )
        assertEquals(
            WindowFocusBucket.OTHER_APP,
            E06FailureClassifier.classifyFocusFromWindowDump(
                "mCurrentFocus=Window{123 u0 com.test.other/$lockCls}",
                testPkg,
                lockCls,
            ),
        )
        assertEquals(
            WindowFocusBucket.OTHER_APP,
            E06FailureClassifier.classifyFocusFromWindowDump(
                "mCurrentFocus=Window{123 u0 com.test.other/.LockActivity}",
                testPkg,
                relLockCls,
            ),
        )
        // Same package, different activity class must NOT match LOCK_ACTIVITY.
        assertEquals(
            WindowFocusBucket.OTHER_APP,
            E06FailureClassifier.classifyFocusFromWindowDump(
                "mCurrentFocus=Window{123 u0 com.test/.OtherActivity}",
                testPkg,
                lockCls,
            ),
        )
        // Exact positives: full component form and exact relative form when class is inside ownPackage.
        assertEquals(
            WindowFocusBucket.LOCK_ACTIVITY,
            E06FailureClassifier.classifyFocusFromWindowDump(
                "mCurrentFocus=Window{123 u0 $testPkg/$lockCls}",
                testPkg,
                lockCls,
            ),
        )
        assertEquals(
            WindowFocusBucket.LOCK_ACTIVITY,
            E06FailureClassifier.classifyFocusFromWindowDump(
                "mCurrentFocus=Window{123 u0 $testPkg/.LockActivity}",
                testPkg,
                relLockCls,
            ),
        )
        // Unparseable / null focus line classifies UNKNOWN.
        assertEquals(
            WindowFocusBucket.UNKNOWN,
            E06FailureClassifier.classifyFocusFromWindowDump("mCurrentFocus=null", testPkg, lockCls),
        )

        // mFocusedApp: prefix spoofs and wrong classes must return false; exact component returns true; missing returns null.
        assertEquals(
            false,
            E06FailureClassifier.classifyFocusedAppIsLock(
                "mFocusedApp=ActivityRecord{456 u0 com.test.other/.LockActivity t9}",
                testPkg,
                lockCls,
            ),
        )
        assertEquals(
            false,
            E06FailureClassifier.classifyFocusedAppIsLock(
                "mFocusedApp=ActivityRecord{456 u0 com.test.other/$lockCls t9}",
                testPkg,
                lockCls,
            ),
        )
        assertEquals(
            false,
            E06FailureClassifier.classifyFocusedAppIsLock(
                "mFocusedApp=ActivityRecord{456 u0 com.test/.OtherActivity t9}",
                testPkg,
                lockCls,
            ),
        )
        assertEquals(
            true,
            E06FailureClassifier.classifyFocusedAppIsLock(
                "mFocusedApp=ActivityRecord{456 u0 $testPkg/$lockCls t9}",
                testPkg,
                lockCls,
            ),
        )
        assertEquals(
            true,
            E06FailureClassifier.classifyFocusedAppIsLock(
                "mFocusedApp=ActivityRecord{456 u0 $testPkg/.LockActivity t9}",
                testPkg,
                relLockCls,
            ),
        )
        assertNull(E06FailureClassifier.classifyFocusedAppIsLock("mFocusedApp=null", testPkg, lockCls))

        // Spoofed SystemUI prefix must NOT match SYSTEMUI_SHADE or SYSTEMUI_OTHER.
        assertEquals(
            WindowFocusBucket.OTHER_APP,
            E06FailureClassifier.classifyFocusFromWindowDump(
                "mCurrentFocus=Window{789 u0 com.android.systemui.spoof/NotificationShade}",
                testPkg,
                lockCls,
            ),
        )
        // End-to-end summary must never emit raw component names.
        val summary = E06FailureClassifier.classifySafe(
            ownPackage = testPkg,
            openRequested = true,
            elapsedMs = 500L,
            serviceBound = true,
            traceSnapshot = HeadTailTraceBuffer().snapshot(),
            currentPackageSupplier = { "com.test.other" },
            focusDumpSupplier = {
                "mCurrentFocus=Window{123 u0 com.test.other/.LockActivity}\n" +
                    "mFocusedApp=ActivityRecord{456 u0 $testPkg/$lockCls t9}"
            },
            visibleDumpSupplier = { "Window #0 Window{123 u0 com.test.other/.LockActivity}" },
            lockIsShowing = true,
            lockStateActive = true,
            serviceRunning = true,
            keyguardLockedSupplier = { false },
            lockActivityClass = lockCls,
        )
        assertEquals(WindowFocusBucket.OTHER_APP, summary.focusBucket)
        assertEquals(true, summary.focusedAppIsLock)
        assertEquals(false, summary.shadeVisibleInWm)
        val formatted = E06FailureClassifier.formatDiagnosticLine(E06Outcome.FAIL, summary, null)
        assertFalse(formatted.contains("com.test.other"))
        assertFalse(formatted.contains(lockCls))
        assertTrue(closedDiagnosticGrammar.matches(formatted))
    }

    @Test
    fun `wiring audit - release builds disable tracing, call sites capture generation before IPC, and E06 uses try-finally with no raw statusbar dumps`() {
        val serviceSrc = source("apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val testSrc = source("apps/child-android/app/src/androidTest/java/com/familyshield/agent/escape/LockEscapeInstrumentedTest.kt")

        // Mutant M-REL-1: dropping BuildConfig.DEBUG allows tracing IPC in release builds.
        assertTrue(serviceSrc.contains("if (!BuildConfig.DEBUG || generation == 0L) return"))
        assertTrue(serviceSrc.contains("internal fun enableE06TraceForTest() {\n            if (!BuildConfig.DEBUG) return"))
        assertTrue(serviceSrc.contains("internal fun disableAndResetE06TraceForTest() {\n            if (!BuildConfig.DEBUG) return"))
        assertTrue(serviceSrc.contains("if (BuildConfig.DEBUG) e06TraceBuffer.disableAndReset()"))
        assertTrue(serviceSrc.contains("e06TraceBuffer.recordIfGenerationMatches("))
        // Every call site in AccessibilityMonitorService must guard on a non-zero generation token captured
        // under BuildConfig.DEBUG before evaluating any extra arguments/IPC.
        val callLines = serviceSrc.lines().withIndex().filter { (_, line) ->
            val trimmed = line.trim()
            (trimmed.startsWith("recordE06FocusLoss(") ||
                trimmed.startsWith("recordE06DismissPostCall(") ||
                trimmed.startsWith("recordE06ExpandPostCall(") ||
                trimmed.startsWith("recordE06PanelResult(") ||
                trimmed.startsWith("recordE06HomeFallbackPostCall(") ||
                trimmed.startsWith("recordE06LauncherSeen("))
        }
        assertTrue("expected guarded recordE06* call sites", callLines.size >= 13)
        val allLines = serviceSrc.lines()
        for ((idx, _) in callLines) {
            val prev = allLines[idx - 1].trim()
            assertTrue(
                "recordE06* call at line ${idx + 1} must be guarded on the line immediately above: $prev",
                prev.contains("Gen != 0L"),
            )
        }

        val e06Block = testSrc.substringAfter("fun al01_e06_notificationShadeCollapsesAndStaysLocked()")
            .substringBefore("fun al01_e10_")
        assertTrue(e06Block.contains("InstrumentationRegistry.getArguments().getString("))
        assertTrue(e06Block.contains("ARG_E06_RUN_NONCE"))
        assertTrue(e06Block.contains("formatDiagnosticFrame("))
        assertTrue(e06Block.contains("enableE06TraceForTest()"))
        assertTrue(e06Block.contains("lockActivityClass = LockActivity::class.java.name"))
        val finallyBlock = e06Block.substringAfter("} finally {")
        assertTrue(
            "E06 finally must detach focusListener",
            finallyBlock.contains("removeOnWindowFocusChangeListener(focusListener)"),
        )
        assertTrue(
            "E06 finally must disable and reset the E06 trace buffer",
            finallyBlock.contains("com.familyshield.agent.services.AccessibilityMonitorService.disableAndResetE06TraceForTest()"),
        )
        assertFalse("E06 must never invoke dumpsys statusbar", e06Block.contains("dumpsys statusbar"))
        assertFalse("E06 must not call legacy string shadeTraceForTest", e06Block.contains("shadeTraceForTest"))
        assertFalse("E06 must not interpolate raw focusDump", e06Block.contains("focus=["))
        assertFalse("E06 must not interpolate raw shadeDump", e06Block.contains("shade=["))
        assertFalse("E06 must not interpolate raw visibleWindows", e06Block.contains("visibleWindows=["))
        // Existing E06 security assertions remain intact and stricter: prove shade took focus, regain focus within 8 s,
        // verify Lock title visibility, and enforce the fail-closed launcher visibility ceiling (1 s on real phones;
        // 2 s on explicit ranchu/goldfish emulator hardware, failing closed via homeToLockMs when unknown).
        assertTrue(e06Block.contains("focusLostLatch.await(4_000L, java.util.concurrent.TimeUnit.MILLISECONDS)"))
        assertTrue(e06Block.contains("focusRegainedLatch.await(8_000L, java.util.concurrent.TimeUnit.MILLISECONDS)"))
        assertTrue(e06Block.contains("device.wait(Until.hasObject(By.pkg(pkg).text(lockTitle)), 3_000L)"))
        assertTrue(e06Block.contains("val isEmulator = isCurrentDeviceEmulator()"))
        assertTrue(e06Block.contains("val ceilingMs = launcherVisibilityCeilingMs(isEmulator)"))
        assertTrue(e06Block.contains("val effectiveLauncherBoundMs: Long? = launcherVisibleMs ?: homeToLockMs"))
        assertTrue(e06Block.contains("effectiveLauncherBoundMs == null || effectiveLauncherBoundMs > ceilingMs"))
        assertTrue(testSrc.contains("internal const val REAL_PHONE_LAUNCHER_CEILING_MS = 1_000L"))
        assertTrue(testSrc.contains("internal const val EMULATOR_LAUNCHER_CEILING_MS = 2_000L"))
        assertTrue(testSrc.contains("return hw == \"ranchu\" || hw == \"goldfish\""))
        assertTrue(e06Block.contains("recordE06LockFocusRegainedForTest(regainedAt)"))
        assertTrue(e06Block.contains("assertTrue(\"LockState must stay active after notification shade\", LockState.isActive(app))"))
        assertTrue(e06Block.contains("assertTrue(\"LockActivity must remain showing after shade collapse\", LockActivity.isShowing)"))
        assertTrue(e06Block.contains("assertEquals(\"Agent PID must remain unchanged (E18)\", pidBefore, Process.myPid())"))
    }

    @Test
    fun `home fallback, launcher-seen, and lock-focus-regained trace records match closed record grammar`() {
        val homeRec = ShadeTraceRecord(
            elapsedMs = 2380L,
            seq = 14,
            slot = TraceSlot.HOME_FALLBACK,
            locked = true,
            ringing = false,
            postCallHasDismissAction15 = false,
            homeReturned = true,
            postCallFocusClass = FocusClass.OTHER_APP,
        )
        val launcherRec = ShadeTraceRecord(
            elapsedMs = 2420L,
            seq = 15,
            slot = TraceSlot.LAUNCHER_SEEN,
            locked = true,
            ringing = false,
            postCallFocusClass = FocusClass.OTHER_APP,
        )
        val regainedRec = ShadeTraceRecord(
            elapsedMs = 2780L,
            seq = 16,
            slot = TraceSlot.LOCK_FOCUS_REGAINED,
            locked = true,
            ringing = false,
            postCallFocusClass = FocusClass.OWN_APP,
        )
        assertTrue(closedRecordGrammar.matches(homeRec.format()))
        assertTrue(homeRec.format().contains("slot=HOME_FALLBACK"))
        assertTrue(homeRec.format().contains("homeReturned=true"))
        assertTrue(closedRecordGrammar.matches(launcherRec.format()))
        assertTrue(launcherRec.format().contains("slot=LAUNCHER_SEEN"))
        assertTrue(closedRecordGrammar.matches(regainedRec.format()))
        assertTrue(regainedRec.format().contains("slot=LOCK_FOCUS_REGAINED"))
    }

    @Test
    fun `multi-line framing - nonce normalization accepts 32 lowercase hex and coerces invalid inputs to none`() {
        val valid = "0123456789abcdef0123456789abcdef"
        assertEquals(valid, E06ShadeDiagnostics.normalizeRunNonce(valid))
        assertEquals("none", E06ShadeDiagnostics.normalizeRunNonce(null))
        assertEquals("none", E06ShadeDiagnostics.normalizeRunNonce(""))
        assertEquals("none", E06ShadeDiagnostics.normalizeRunNonce("none"))
        assertEquals("none", E06ShadeDiagnostics.normalizeRunNonce(valid.uppercase()))
        assertEquals("none", E06ShadeDiagnostics.normalizeRunNonce(valid.dropLast(1)))
        assertEquals("none", E06ShadeDiagnostics.normalizeRunNonce("${valid}0"))
        assertEquals("none", E06ShadeDiagnostics.normalizeRunNonce("0123456789abcdef0123456789abcdeg"))
        assertEquals("none", E06ShadeDiagnostics.normalizeRunNonce("$valid extra"))
    }

    @Test
    fun `multi-line framing - empty trace emits single header part with crc 00000000`() {
        val nonce = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
        val summary = E06FailureClassifier.classifySafe(
            ownPackage = ownPkg,
            openRequested = true,
            elapsedMs = 8_000L,
            serviceBound = false,
            traceSnapshot = null,
            currentPackageSupplier = { null },
            focusDumpSupplier = { null },
            visibleDumpSupplier = { null },
            lockIsShowing = false,
            lockStateActive = true,
            serviceRunning = false,
            keyguardLockedSupplier = { false },
        )
        val frame = E06FailureClassifier.formatDiagnosticFrame(
            outcome = E06Outcome.FAIL,
            summary = summary,
            trace = null,
            runNonce = nonce,
        )
        assertEquals(1, frame.size)
        val header = frame.single()
        assertTrue("header must match closed grammar: $header", closedFrameHeaderGrammar.matches(header))
        assertTrue(header.contains("run=$nonce part=0/1 outcome=FAIL "))
        assertTrue(header.endsWith(" total=0 crc=00000000"))
        assertTrue(E06ShadeDiagnostics.allLinesWithinByteLimit(frame, E06ShadeDiagnostics.MAX_FRAME_LINE_BYTES))
    }

    @Test
    fun `multi-line framing - deterministic 2-record frame matches closed grammar and IEEE CRC32 over role payloads`() {
        val nonce = "00112233445566778899aabbccddeeff"
        val buf = HeadTailTraceBuffer()
        buf.record(
            elapsedMs = 15L,
            slot = TraceSlot.TRIGGER_WINDOW_STATE,
            locked = true,
            ringing = false,
            dismissReturned = false,
            postCallHasDismissAction15 = true,
            postCallFocusClass = FocusClass.SYSTEMUI_SYSTEM,
        )
        buf.record(
            elapsedMs = 40L,
            slot = TraceSlot.PANEL_COLLAPSE,
            locked = true,
            ringing = false,
            panelResult = PanelCheckResult.REFUSED,
            panelOffersCollapse = true,
            panelAreaPct = 92,
            panelScannedNodes = 14,
            panelActionIds = listOf(16, 524288),
        )
        val snapshot = buf.snapshot()
        val summary = E06FailureClassifier.classifySafe(
            ownPackage = ownPkg,
            openRequested = true,
            elapsedMs = 8_005L,
            serviceBound = true,
            traceSnapshot = snapshot,
            currentPackageSupplier = { ShadePolicy.SHADE_PACKAGE },
            focusDumpSupplier = { "mCurrentFocus=Window{1 u0 com.android.systemui/NotificationShade}" },
            visibleDumpSupplier = { "Window #0 Window{1 u0 com.android.systemui/NotificationShade}" },
            lockIsShowing = false,
            lockStateActive = true,
            serviceRunning = true,
            keyguardLockedSupplier = { false },
        )

        val frame = E06FailureClassifier.formatDiagnosticFrame(
            outcome = E06Outcome.FAIL,
            summary = summary,
            trace = snapshot,
            runNonce = nonce,
        )
        assertEquals(3, frame.size)
        assertTrue(closedFrameHeaderGrammar.matches(frame[0]))

        val expectedRolePayloads = listOf(
            "role=H1 t=15 seq=1 slot=TRIGGER_WINDOW_STATE locked=true ringing=false dismissReturned=false postCallHasAction15=true postCallFocus=SYSTEMUI_SYSTEM",
            "role=H2 t=40 seq=2 slot=PANEL_COLLAPSE locked=true ringing=false panel=REFUSED offers=true areaPct=92 scanned=14 ids=16+524288",
        )
        val crc = CRC32()
        crc.update(expectedRolePayloads.joinToString("\n").toByteArray(Charsets.US_ASCII))
        val expectedCrcHex = String.format(java.util.Locale.US, "%08x", crc.value)

        // Mutant M-FRAME-CRC: changing the CRC input framing breaks this golden assertion.
        assertEquals("1738dc5b", expectedCrcHex)
        assertTrue(frame[0].endsWith(" total=2 crc=$expectedCrcHex"))
        assertEquals("AL01_E06_DIAG v=1 run=$nonce part=1/3 ${expectedRolePayloads[0]}", frame[1])
        assertEquals("AL01_E06_DIAG v=1 run=$nonce part=2/3 ${expectedRolePayloads[1]}", frame[2])

        for (i in 1 until frame.size) {
            val match = closedFrameRecordPrefixGrammar.matchEntire(frame[i])
            assertTrue("record $i must match closed frame prefix: ${frame[i]}", match != null)
            val recordBody = match!!.groups["record"]!!.value
            assertTrue("record $i body must match closed record grammar: $recordBody", closedRecordGrammar.matches(recordBody))
        }
    }

    private fun buildWorstCaseCappedFrame(nonce: String): List<String> {
        val maxActionIds = (0 until E06ShadeDiagnostics.MAX_PANEL_ACTION_IDS).map { idx ->
            Int.MAX_VALUE - (E06ShadeDiagnostics.MAX_PANEL_ACTION_IDS - 1 - idx)
        }
        val head = (1..E06ShadeDiagnostics.DEFAULT_HEAD_CAPACITY).map { seq ->
            ShadeTraceRecord(
                elapsedMs = Long.MAX_VALUE,
                seq = seq,
                slot = TraceSlot.TRIGGER_WINDOW_STATE,
                locked = false,
                ringing = false,
                dismissReturned = false,
                postCallHasDismissAction15 = false,
                expandReturned = false,
                postCallFocusClass = FocusClass.SYSTEMUI_SYSTEM,
                panelResult = PanelCheckResult.NOT_TARGET,
                panelOffersCollapse = false,
                panelAreaPct = 100,
                panelScannedNodes = ShadePolicy.MAX_COLLAPSE_SCAN_NODES,
                panelActionIds = maxActionIds,
            )
        }
        val droppedMiddle = Int.MAX_VALUE - E06ShadeDiagnostics.DEFAULT_HEAD_CAPACITY - E06ShadeDiagnostics.DEFAULT_TAIL_CAPACITY
        val tail = (1..E06ShadeDiagnostics.DEFAULT_TAIL_CAPACITY).map { idx ->
            ShadeTraceRecord(
                elapsedMs = Long.MAX_VALUE,
                seq = E06ShadeDiagnostics.DEFAULT_HEAD_CAPACITY + droppedMiddle + idx,
                slot = TraceSlot.TRIGGER_WINDOW_STATE,
                locked = false,
                ringing = false,
                dismissReturned = false,
                postCallHasDismissAction15 = false,
                expandReturned = false,
                postCallFocusClass = FocusClass.SYSTEMUI_SYSTEM,
                panelResult = PanelCheckResult.NOT_TARGET,
                panelOffersCollapse = false,
                panelAreaPct = 100,
                panelScannedNodes = ShadePolicy.MAX_COLLAPSE_SCAN_NODES,
                panelActionIds = maxActionIds,
            )
        }
        val snapshot = TraceSnapshot(
            head = head,
            droppedMiddle = droppedMiddle,
            tail = tail,
            totalRecorded = Int.MAX_VALUE,
            timelineClass = PostCallTimelineClass.DISMISS_ACCEPTED_UNCONFIRMED_FOCUS,
        )
        val summary = E06FailureSummary(
            openRequested = false,
            elapsedMs = Long.MAX_VALUE,
            traceState = TraceState.EVENTS,
            timelineClass = PostCallTimelineClass.DISMISS_ACCEPTED_UNCONFIRMED_FOCUS,
            postPkgBucket = PostPackageBucket.SYSTEMUI,
            focusBucket = WindowFocusBucket.SYSTEMUI_SHADE,
            focusedAppIsLock = false,
            shadeVisibleInWm = false,
            lockIsShowing = false,
            lockStateActive = false,
            serviceRunning = false,
            keyguardLocked = false,
            headCount = head.size,
            droppedMiddle = droppedMiddle,
            tailCount = tail.size,
        )
        return E06FailureClassifier.formatDiagnosticFrame(
            outcome = E06Outcome.FAIL,
            summary = summary,
            trace = snapshot,
            runNonce = nonce,
        )
    }

    @Test
    fun `multi-line framing - every line stays at or under 512 bytes with every field at its cap`() {
        val nonce = "ffffffffffffffffffffffffffffffff"
        val frame = buildWorstCaseCappedFrame(nonce)
        assertEquals(25, frame.size)
        assertTrue("header must match closed grammar: ${frame[0]}", closedFrameHeaderGrammar.matches(frame[0]))
        for (idx in frame.indices) {
            val line = frame[idx]
            assertTrue("line $idx must be printable ASCII", line.all { ch -> ch.code in 0x20..0x7E })
            val bytes = line.toByteArray(Charsets.UTF_8).size
            assertTrue(
                "line $idx exceeded ${E06ShadeDiagnostics.MAX_FRAME_LINE_BYTES} bytes: $bytes",
                bytes <= E06ShadeDiagnostics.MAX_FRAME_LINE_BYTES,
            )
        }
        assertTrue(E06ShadeDiagnostics.allLinesWithinByteLimit(frame, E06ShadeDiagnostics.MAX_FRAME_LINE_BYTES))

        // Also check longest TraceState ("SERVICE_UNBOUND") header line at cap.
        val unboundSummary = E06FailureSummary(
            openRequested = false,
            elapsedMs = Long.MAX_VALUE,
            traceState = TraceState.SERVICE_UNBOUND,
            timelineClass = PostCallTimelineClass.DISMISS_ACCEPTED_UNCONFIRMED_FOCUS,
            postPkgBucket = PostPackageBucket.SYSTEMUI,
            focusBucket = WindowFocusBucket.SYSTEMUI_SHADE,
            focusedAppIsLock = false,
            shadeVisibleInWm = false,
            lockIsShowing = false,
            lockStateActive = false,
            serviceRunning = false,
            keyguardLocked = false,
            headCount = 0,
            droppedMiddle = 0,
            tailCount = 0,
        )
        val unboundFrame = E06FailureClassifier.formatDiagnosticFrame(
            outcome = E06Outcome.FAIL,
            summary = unboundSummary,
            trace = null,
            runNonce = nonce,
        )
        assertTrue(E06ShadeDiagnostics.allLinesWithinByteLimit(unboundFrame, E06ShadeDiagnostics.MAX_FRAME_LINE_BYTES))
    }

    @Test
    fun `multi-line framing - separate parameterized length check fails when limit is lowered by one`() {
        // Mutant M-FRAME-LEN: ignoring maxBytes or relaxing <= causes the actualMax - 1 check to pass.
        val nonce = "0123456789abcdef0123456789abcdef"
        val frame = buildWorstCaseCappedFrame(nonce)
        val actualMaxBytes = frame.maxOf { it.toByteArray(Charsets.UTF_8).size }
        assertTrue("worst-case line must stay <= 512 bytes (got $actualMaxBytes)", actualMaxBytes <= E06ShadeDiagnostics.MAX_FRAME_LINE_BYTES)
        assertTrue(
            "frame must pass at exact max line byte length ($actualMaxBytes)",
            E06ShadeDiagnostics.allLinesWithinByteLimit(frame, maxBytes = actualMaxBytes),
        )
        assertFalse(
            "frame must fail when limit is lowered by one (${actualMaxBytes - 1})",
            E06ShadeDiagnostics.allLinesWithinByteLimit(frame, maxBytes = actualMaxBytes - 1),
        )
    }

    private fun source(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("not found from ${System.getProperty("user.dir")}: $relative")
    }
}
