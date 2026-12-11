package com.familyshield.agent.enforcement

import com.familyshield.agent.network.dto.RequestDecisionDto
import com.familyshield.agent.telemetry.EnforcementScreenTracker
import java.io.File
import java.time.Instant
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * Unit tests for [TimeRequestNoticePolicy] and 7-locale Bureau string parity (#1710).
 *
 * Mutant contracts (AGENTS.md §3):
 * - M-1710-1 (foreground suppression): dropping `askParentInForeground` emits a duplicate OS
 *   notification while `AskParentActivity` is open and fails `suppressedWhileAskParentInForeground`.
 * - M-1710-2 (deduplication): dropping `candidate.key in updatedAnnounced` re-emits the same
 *   answer on every rules refresh and fails `deduplicatesRepeatedRulesRefreshes`.
 * - M-1710-3 (decline routing): ignoring `decision == "decline"` fails `emitsDeclinedNoticeOnce`.
 * - M-1710-4 (strict requestId): matching a different `requestId` fails `matchesRequestIdStrictlyAndIgnoresUnrelatedDecisions`.
 */
class TimeRequestNoticePolicyTest {

    private val baseMs = Instant.parse("2026-12-12T00:15:00Z").toEpochMilli()

    @Before
    fun setUp() {
        EnforcementScreenTracker.reset()
    }

    @After
    fun tearDown() {
        EnforcementScreenTracker.reset()
    }

    @Test
    fun emitsApprovedNoticeOnceWhenAskParentNotInForeground() {
        val tracked = listOf(TrackedTimeRequest(requestId = "req-1", sentAtMs = baseMs))
        val grant = RequestDecisionDto(
            requestType = "time",
            decision = "grant",
            requestId = "req-1",
            minutes = 30,
            resolvedAt = "2026-12-12T00:16:00Z",
        )

        val plan = TimeRequestNoticePolicy.selectNewNotices(
            decisions = listOf(grant),
            trackedRequests = tracked,
            announcedKeys = emptySet(),
            askParentInForeground = false,
            nowMs = baseMs + 60_000L,
        )

        assertEquals(1, plan.notices.size)
        val notice = plan.notices.single()
        assertEquals(TimeRequestReplyKind.GRANTED, notice.kind)
        assertEquals(30, notice.grantedMinutes)
        assertEquals("req-1", notice.matchedRequestId)
        assertTrue(notice.decisionKey in plan.announcedKeys)
        assertTrue(plan.remainingRequests.isEmpty())
    }

    @Test
    fun emitsDeclinedNoticeOnce() {
        val tracked = listOf(TrackedTimeRequest(requestId = "req-2", sentAtMs = baseMs))
        val decline = RequestDecisionDto(
            requestType = "time",
            decision = "decline",
            requestId = "req-2",
            minutes = null,
            resolvedAt = "2026-12-12T00:18:00Z",
        )

        val plan = TimeRequestNoticePolicy.selectNewNotices(
            decisions = listOf(decline),
            trackedRequests = tracked,
            announcedKeys = emptySet(),
            askParentInForeground = false,
            nowMs = baseMs + 180_000L,
        )

        assertEquals(1, plan.notices.size)
        val notice = plan.notices.single()
        assertEquals(TimeRequestReplyKind.DECLINED, notice.kind)
        assertNull(notice.grantedMinutes)
        assertEquals("req-2", notice.matchedRequestId)
        assertTrue(notice.decisionKey in plan.announcedKeys)
        assertTrue(plan.remainingRequests.isEmpty())
    }

    @Test
    fun deduplicatesRepeatedRulesRefreshes() {
        val tracked = listOf(TrackedTimeRequest(requestId = "req-1", sentAtMs = baseMs))
        val decision = RequestDecisionDto(
            requestType = "time",
            decision = "grant",
            requestId = "req-1",
            minutes = 60,
            resolvedAt = "2026-12-12T00:16:00Z",
        )

        val first = TimeRequestNoticePolicy.selectNewNotices(
            decisions = listOf(decision),
            trackedRequests = tracked,
            announcedKeys = emptySet(),
            askParentInForeground = false,
            nowMs = baseMs + 60_000L,
        )
        assertEquals(1, first.notices.size)

        // Second refresh with same decision (even if a legacy tracked request were still present) emits nothing.
        val second = TimeRequestNoticePolicy.selectNewNotices(
            decisions = listOf(decision),
            trackedRequests = listOf(TrackedTimeRequest(requestId = null, sentAtMs = baseMs)),
            announcedKeys = first.announcedKeys,
            askParentInForeground = false,
            nowMs = baseMs + 120_000L,
        )
        assertTrue(second.notices.isEmpty())
    }

    @Test
    fun suppressedWhileAskParentInForeground() {
        val tracked = listOf(TrackedTimeRequest(requestId = "req-fg", sentAtMs = baseMs))
        val decline = RequestDecisionDto(
            requestType = "time",
            decision = "decline",
            requestId = "req-fg",
            resolvedAt = "2026-12-12T00:16:00Z",
        )

        val plan = TimeRequestNoticePolicy.selectNewNotices(
            decisions = listOf(decline),
            trackedRequests = tracked,
            announcedKeys = emptySet(),
            askParentInForeground = true,
            nowMs = baseMs + 60_000L,
        )

        assertTrue(plan.notices.isEmpty())
        assertEquals(1, plan.remainingRequests.size)
        assertTrue(plan.announcedKeys.isEmpty())
    }

    @Test
    fun handlesSequentialGrantThenDeclineInOrderWithoutCrossContamination() {
        val grant = RequestDecisionDto(
            requestType = "time",
            decision = "grant",
            requestId = "req-a",
            minutes = 15,
            resolvedAt = "2026-12-12T00:16:00Z",
        )
        val first = TimeRequestNoticePolicy.selectNewNotices(
            decisions = listOf(grant),
            trackedRequests = listOf(TrackedTimeRequest(requestId = "req-a", sentAtMs = baseMs)),
            announcedKeys = emptySet(),
            askParentInForeground = false,
            nowMs = baseMs + 60_000L,
        )
        assertEquals(1, first.notices.size)
        assertEquals(TimeRequestReplyKind.GRANTED, first.notices.single().kind)
        assertEquals(15, first.notices.single().grantedMinutes)

        // Second request sent after the first was answered; server still returns both in 2h window.
        val decline = RequestDecisionDto(
            requestType = "time",
            decision = "decline",
            requestId = "req-b",
            resolvedAt = "2026-12-12T00:19:00Z",
        )
        val second = TimeRequestNoticePolicy.selectNewNotices(
            decisions = listOf(decline, grant),
            trackedRequests = listOf(
                TrackedTimeRequest(
                    requestId = "req-b",
                    sentAtMs = baseMs + 180_000L,
                    seenDecisionKeys = setOf(RequestReplyPolicy.decisionKey(grant)),
                ),
            ),
            announcedKeys = first.announcedKeys,
            askParentInForeground = false,
            nowMs = baseMs + 240_000L,
        )
        assertEquals(1, second.notices.size)
        assertEquals(TimeRequestReplyKind.DECLINED, second.notices.single().kind)
        assertEquals("req-b", second.notices.single().matchedRequestId)
    }

    @Test
    fun matchesRequestIdStrictlyAndIgnoresUnrelatedDecisions() {
        val tracked = listOf(TrackedTimeRequest(requestId = "req-new", sentAtMs = baseMs))
        val wrongId = RequestDecisionDto(
            requestType = "time",
            decision = "decline",
            requestId = "req-other",
            resolvedAt = "2026-12-12T00:16:00Z",
        )
        val noId = RequestDecisionDto(
            requestType = "time",
            decision = "grant",
            requestId = null,
            minutes = 30,
            resolvedAt = "2026-12-12T00:16:00Z",
        )
        val accessDecision = RequestDecisionDto(
            requestType = "access",
            decision = "kept_blocked",
            requestId = "req-new",
            packageId = "com.example.game",
            resolvedAt = "2026-12-12T00:16:00Z",
        )
        val zeroMinuteGrant = RequestDecisionDto(
            requestType = "time",
            decision = "grant",
            requestId = "req-new",
            minutes = 0,
            resolvedAt = "2026-12-12T00:16:00Z",
        )

        val plan = TimeRequestNoticePolicy.selectNewNotices(
            decisions = listOf(wrongId, noId, accessDecision, zeroMinuteGrant),
            trackedRequests = tracked,
            announcedKeys = emptySet(),
            askParentInForeground = false,
            nowMs = baseMs + 60_000L,
        )

        assertTrue(plan.notices.isEmpty())
        assertEquals(1, plan.remainingRequests.size)
    }

    @Test
    fun ignoresColdStartHistoricalDecisionsAndExpiredRequests() {
        val decision = RequestDecisionDto(
            requestType = "time",
            decision = "grant",
            requestId = "req-old",
            minutes = 30,
            resolvedAt = "2026-12-12T00:16:00Z",
        )

        // No tracked request -> no notice (e.g. cold start or proactive parent grant).
        val noPending = TimeRequestNoticePolicy.selectNewNotices(
            decisions = listOf(decision),
            trackedRequests = emptyList(),
            announcedKeys = emptySet(),
            askParentInForeground = false,
            nowMs = baseMs + 60_000L,
        )
        assertTrue(noPending.notices.isEmpty())

        // Expired tracked request (>2h old) is pruned and ignored.
        val expired = TimeRequestNoticePolicy.selectNewNotices(
            decisions = listOf(decision),
            trackedRequests = listOf(TrackedTimeRequest(requestId = "req-old", sentAtMs = baseMs)),
            announcedKeys = emptySet(),
            askParentInForeground = false,
            nowMs = baseMs + TimeRequestNoticePolicy.TRACKING_WINDOW_MS + 1_000L,
        )
        assertTrue(expired.notices.isEmpty())
        assertTrue(expired.remainingRequests.isEmpty())
    }

    @Test
    fun legacyRequestWithoutIdMatchesByTimestampAndSkipsSeenKeys() {
        val oldGrant = RequestDecisionDto(
            requestType = "time",
            decision = "grant",
            minutes = 15,
            resolvedAt = "2026-12-12T00:14:00Z",
        )
        val newDecline = RequestDecisionDto(
            requestType = "time",
            decision = "decline",
            resolvedAt = "2026-12-12T00:16:00Z",
        )
        val tracked = listOf(
            TrackedTimeRequest(
                requestId = null,
                sentAtMs = baseMs,
                seenDecisionKeys = setOf(RequestReplyPolicy.decisionKey(oldGrant)),
            ),
        )

        val plan = TimeRequestNoticePolicy.selectNewNotices(
            decisions = listOf(oldGrant, newDecline),
            trackedRequests = tracked,
            announcedKeys = emptySet(),
            askParentInForeground = false,
            nowMs = baseMs + 60_000L,
        )

        assertEquals(1, plan.notices.size)
        assertEquals(TimeRequestReplyKind.DECLINED, plan.notices.single().kind)
    }

    @Test
    fun enforcementScreenTrackerReportsAskParentVisibilityByInstance() {
        val blockInst = Any()
        val askInst = Any()

        EnforcementScreenTracker.onResumed("com.familyshield.agent.enforcement.BlockActivity", instance = blockInst)
        assertFalse(EnforcementScreenTracker.isScreenVisible("AskParentActivity"))

        EnforcementScreenTracker.onResumed("com.familyshield.agent.ui.request.AskParentActivity", instance = askInst)
        assertTrue(EnforcementScreenTracker.isScreenVisible("AskParentActivity"))

        EnforcementScreenTracker.onPaused("com.familyshield.agent.ui.request.AskParentActivity", instance = askInst)
        assertFalse(EnforcementScreenTracker.isScreenVisible("AskParentActivity"))
    }

    @Test
    fun allSevenLocalesCarryExactBureauStringsForTimeRequestNotice() {
        val expected = mapOf(
            "values" to Pair(
                "Your parent added %1\$s.",
                "Not today. No time was added.",
            ),
            "values-ar" to Pair(
                "أضاف وليّ أمرك %1\$s.",
                "ليس اليوم. لم يُضَف وقت.",
            ),
            "values-fr" to Pair(
                "Ton parent a ajouté %1\$s.",
                "Pas aujourd’hui. Aucun temps n’a été ajouté.",
            ),
            "values-in" to Pair(
                "Orang tuamu menambahkan %1\$s.",
                "Tidak hari ini. Tidak ada waktu yang ditambahkan.",
            ),
            "values-ms" to Pair(
                "Ibu bapa kamu menambah %1\$s.",
                "Bukan hari ini. Tiada masa ditambah.",
            ),
            "values-tr" to Pair(
                "Ebeveynin %1\$s ekledi.",
                "Bugün değil. Süre eklenmedi.",
            ),
            "values-ur" to Pair(
                "آپ کے والدین نے %1\$s کا اضافہ کیا۔",
                "آج نہیں۔ وقت شامل نہیں کیا گیا۔",
            ),
        )

        val resDir = File("src/main/res").takeIf { it.isDirectory }
            ?: File("app/src/main/res")
        assertTrue("Expected Android res directory at ${resDir.absolutePath}", resDir.isDirectory)

        for ((folder, pair) in expected) {
            val xml = File(resDir, "$folder/strings.xml").readText(Charsets.UTF_8)
            assertTrue(
                "Missing/mismatched approved string in $folder",
                xml.contains("""<string name="time_request_notice_approved">${pair.first}</string>"""),
            )
            assertTrue(
                "Missing/mismatched declined string in $folder",
                xml.contains("""<string name="time_request_notice_declined">${pair.second}</string>"""),
            )
        }
    }
}
