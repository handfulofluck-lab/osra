package com.familyshield.agent.enforcement

import com.familyshield.agent.network.dto.RequestDecisionDto
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * #1295: C-02 block screen and C-03 screen-time request screen must update live when the parent
 * answers (Allow, Keep blocked, +15/+30 min grant, or Decline) without requiring a trip through Home.
 */
class RequestReplyPolicyTest {

    private val sentAtMs = 1_796_285_000_000L // 2026-12-03T08:03:20Z

    @Test
    fun `explicit kept_blocked matching active requestId moves C-02 from WAITING to DENIED`() {
        // Mutant: ignore kept_blocked or return WAITING even when requestId matches.
        val decisions = listOf(
            RequestDecisionDto(
                requestType = "access",
                decision = "kept_blocked",
                packageId = "com.example.game",
                requestId = "req-123",
                resolvedAt = "2026-12-03T08:04:00Z",
            ),
        )
        assertEquals(
            AccessRequestUiState.DENIED,
            RequestReplyPolicy.resolveAccessRequestState(
                currentState = AccessRequestUiState.WAITING,
                activePackageId = "com.example.game",
                activeRequestId = "req-123",
                requestSentAtMs = sentAtMs,
                decisions = decisions,
            ),
        )
    }

    @Test
    fun `unrelated sync or still-blocked rule without explicit kept_blocked keeps C-02 WAITING`() {
        // Codex #1295 acceptance: a still-blocked rule is insufficient evidence that the parent said no.
        // Mutant: treat empty decisions or another app's kept_blocked as DENIED.
        assertEquals(
            AccessRequestUiState.WAITING,
            RequestReplyPolicy.resolveAccessRequestState(
                currentState = AccessRequestUiState.WAITING,
                activePackageId = "com.example.game",
                activeRequestId = "req-123",
                requestSentAtMs = sentAtMs,
                decisions = emptyList(),
            ),
        )
        val otherAppDenied = listOf(
            RequestDecisionDto(
                requestType = "access",
                decision = "kept_blocked",
                packageId = "com.other.app",
                requestId = "req-other",
                resolvedAt = "2026-12-03T08:04:00Z",
            ),
        )
        assertEquals(
            AccessRequestUiState.WAITING,
            RequestReplyPolicy.resolveAccessRequestState(
                currentState = AccessRequestUiState.WAITING,
                activePackageId = "com.example.game",
                activeRequestId = "req-123",
                requestSentAtMs = sentAtMs,
                decisions = otherAppDenied,
            ),
        )
    }

    @Test
    fun `earlier denied requestId for the same app does not deny a newer request`() {
        // Mutant: match only by packageId and ignore mismatched requestId.
        val earlierDenial = listOf(
            RequestDecisionDto(
                requestType = "access",
                decision = "kept_blocked",
                packageId = "com.example.game",
                requestId = "req-old",
                resolvedAt = "2026-12-03T08:04:00Z",
            ),
        )
        assertEquals(
            AccessRequestUiState.WAITING,
            RequestReplyPolicy.resolveAccessRequestState(
                currentState = AccessRequestUiState.WAITING,
                activePackageId = "com.example.game",
                activeRequestId = "req-new",
                requestSentAtMs = sentAtMs,
                decisions = earlierDenial,
            ),
        )
    }

    @Test
    fun `idle C-02 screen never enters DENIED when child did not send a request`() {
        // Mutant: drop currentState != WAITING guard.
        val denial = listOf(
            RequestDecisionDto(
                requestType = "access",
                decision = "kept_blocked",
                packageId = "com.example.game",
                requestId = "req-123",
                resolvedAt = "2026-12-03T08:04:00Z",
            ),
        )
        assertEquals(
            AccessRequestUiState.IDLE,
            RequestReplyPolicy.resolveAccessRequestState(
                currentState = AccessRequestUiState.IDLE,
                activePackageId = "com.example.game",
                activeRequestId = "req-123",
                requestSentAtMs = sentAtMs,
                decisions = denial,
            ),
        )
    }

    @Test
    fun `C-03 time request resolves to GRANTED on live bonus_time or increased bonusMinutesToday`() {
        // Ahmed row B4 (#1295): +15 min grant clears "Waiting for a reply" immediately.
        // Mutant: ignore liveGrantedMinutes or bonusMinutesToday increase.
        assertEquals(
            TimeRequestReply(TimeRequestReplyKind.GRANTED, grantedMinutes = 15),
            RequestReplyPolicy.resolveTimeRequestReply(
                isWaiting = true,
                pendingSentAtMs = sentAtMs,
                baselineBonusMinutes = 0,
                currentBonusMinutes = 0,
                decisions = emptyList(),
                liveGrantedMinutes = 15,
            ),
        )
        assertEquals(
            TimeRequestReply(TimeRequestReplyKind.GRANTED, grantedMinutes = 30),
            RequestReplyPolicy.resolveTimeRequestReply(
                isWaiting = true,
                pendingSentAtMs = sentAtMs,
                baselineBonusMinutes = 15,
                currentBonusMinutes = 45,
                decisions = emptyList(),
            ),
        )
    }

    @Test
    fun `C-03 time request resolves to DECLINED only on explicit decline and stays WAITING on unrelated sync`() {
        // Mutant: clear waiting on unchanged bonus or stale decline from before the request.
        assertEquals(
            TimeRequestReply(TimeRequestReplyKind.WAITING),
            RequestReplyPolicy.resolveTimeRequestReply(
                isWaiting = true,
                pendingSentAtMs = sentAtMs,
                baselineBonusMinutes = 15,
                currentBonusMinutes = 15,
                decisions = emptyList(),
            ),
        )
        val staleDecline = listOf(
            RequestDecisionDto(
                requestType = "time",
                decision = "decline",
                resolvedAt = "2026-12-03T07:00:00Z", // > 1 hour before sentAtMs
            ),
        )
        assertEquals(
            TimeRequestReply(TimeRequestReplyKind.WAITING),
            RequestReplyPolicy.resolveTimeRequestReply(
                isWaiting = true,
                pendingSentAtMs = sentAtMs,
                baselineBonusMinutes = 0,
                currentBonusMinutes = 0,
                decisions = staleDecline,
            ),
        )
        val freshDecline = listOf(
            RequestDecisionDto(
                requestType = "time",
                decision = "decline",
                resolvedAt = "2026-12-03T08:04:00Z",
            ),
        )
        assertEquals(
            TimeRequestReply(TimeRequestReplyKind.DECLINED),
            RequestReplyPolicy.resolveTimeRequestReply(
                isWaiting = true,
                pendingSentAtMs = sentAtMs,
                baselineBonusMinutes = 0,
                currentBonusMinutes = 0,
                decisions = freshDecline,
            ),
        )
        assertNull(
            RequestReplyPolicy.resolveTimeRequestReply(
                isWaiting = false,
                pendingSentAtMs = sentAtMs,
                baselineBonusMinutes = 0,
                currentBonusMinutes = 15,
                decisions = freshDecline,
            ),
        )
    }

    @Test
    fun `C-03 successive requests - a decline already seen before sending does not answer the new request`() {
        // Codex #1486 review: parent declined the previous request 60 s before the child sent a new one; that
        // decline is still in the rules snapshot and inside the clock-skew window. Mutant: drop the exclusion.
        val previousDecline = RequestDecisionDto(
            requestType = "time",
            decision = "decline",
            resolvedAt = "2026-12-03T08:02:20Z", // 60 s before sentAtMs (08:03:20Z)
        )
        val seen = RequestReplyPolicy.timeDecisionKeys(listOf(previousDecline))
        assertEquals(
            TimeRequestReply(TimeRequestReplyKind.WAITING),
            RequestReplyPolicy.resolveTimeRequestReply(
                isWaiting = true,
                pendingSentAtMs = sentAtMs,
                baselineBonusMinutes = 0,
                currentBonusMinutes = 0,
                decisions = listOf(previousDecline),
                excludedDecisionKeys = seen,
            ),
        )
        // The parent then declines the NEW request: that one is not in the pre-send snapshot.
        val newDecline = RequestDecisionDto(
            requestType = "time",
            decision = "decline",
            resolvedAt = "2026-12-03T08:04:30Z",
        )
        assertEquals(
            TimeRequestReply(TimeRequestReplyKind.DECLINED),
            RequestReplyPolicy.resolveTimeRequestReply(
                isWaiting = true,
                pendingSentAtMs = sentAtMs,
                baselineBonusMinutes = 0,
                currentBonusMinutes = 0,
                decisions = listOf(newDecline, previousDecline),
                excludedDecisionKeys = seen,
            ),
        )
        // A grant of the new request after an earlier seen decline still resolves GRANTED.
        val newGrant = RequestDecisionDto(requestType = "time", decision = "grant", minutes = 15, resolvedAt = "2026-12-03T08:05:00Z")
        assertEquals(
            TimeRequestReply(TimeRequestReplyKind.GRANTED, grantedMinutes = 15),
            RequestReplyPolicy.resolveTimeRequestReply(
                isWaiting = true,
                pendingSentAtMs = sentAtMs,
                baselineBonusMinutes = 0,
                currentBonusMinutes = 0,
                decisions = listOf(previousDecline, newGrant),
                excludedDecisionKeys = seen,
            ),
        )
    }

    @Test
    fun `C-03 an earlier decline first synchronized AFTER the new request does not answer it`() {
        // Codex #1486 re-check: the previous request's decline was not yet in the pre-send snapshot and lands
        // inside the skew window after sending. With request ids, only the matching decision answers.
        val lateEarlierDecline = RequestDecisionDto(
            requestType = "time",
            decision = "decline",
            requestId = "req-old",
            resolvedAt = "2026-12-03T08:02:20Z",
        )
        val legacyDecline = RequestDecisionDto(requestType = "time", decision = "decline", resolvedAt = "2026-12-03T08:03:00Z")
        assertEquals(
            TimeRequestReply(TimeRequestReplyKind.WAITING),
            RequestReplyPolicy.resolveTimeRequestReply(
                isWaiting = true,
                pendingSentAtMs = sentAtMs,
                baselineBonusMinutes = 0,
                currentBonusMinutes = 0,
                decisions = listOf(lateEarlierDecline, legacyDecline),
                excludedDecisionKeys = emptySet(),
                activeRequestId = "req-new",
            ),
        )
        val ownDecline = lateEarlierDecline.copy(requestId = "req-new", resolvedAt = "2026-12-03T08:04:30Z")
        assertEquals(
            TimeRequestReply(TimeRequestReplyKind.DECLINED),
            RequestReplyPolicy.resolveTimeRequestReply(
                isWaiting = true,
                pendingSentAtMs = sentAtMs,
                baselineBonusMinutes = 0,
                currentBonusMinutes = 0,
                decisions = listOf(lateEarlierDecline, ownDecline),
                activeRequestId = "req-new",
            ),
        )
        val ownGrant = RequestDecisionDto(requestType = "time", decision = "grant", minutes = 30, requestId = "req-new", resolvedAt = "2026-12-03T08:05:00Z")
        assertEquals(
            TimeRequestReply(TimeRequestReplyKind.GRANTED, grantedMinutes = 30),
            RequestReplyPolicy.resolveTimeRequestReply(
                isWaiting = true,
                pendingSentAtMs = sentAtMs,
                baselineBonusMinutes = 0,
                currentBonusMinutes = 0,
                decisions = listOf(lateEarlierDecline, ownGrant),
                activeRequestId = "req-new",
            ),
        )
    }

    @Test
    fun `BlockActivity, AskParentActivity, RuleRepository, and CommandDispatcher wire live #1295 updates`() {
        // Mutant: remove rulesChangedListener subscription from BlockActivity or AskParentActivity,
        // drop rulesChangedListeners fire from RuleRepository.addBonusMinutes, or omit
        // AskParentActivity.clearPendingRequest from CommandDispatcher's bonus_time handler.
        val blockSrc = locate("src/main/java/com/familyshield/agent/enforcement/BlockActivity.kt").readText()
        assertTrue(blockSrc.contains("rules.addRulesChangedListener(rulesChangedListener)"))
        assertTrue(blockSrc.contains("rules.removeRulesChangedListener(rulesChangedListener)"))
        assertTrue(blockSrc.contains("runOnUiThread"))
        assertTrue(blockSrc.contains("RequestReplyPolicy.resolveAccessRequestState("))

        val askSrc = locate("src/main/java/com/familyshield/agent/ui/request/AskParentActivity.kt").readText()
        assertTrue(askSrc.contains("rules.addRulesChangedListener(rulesChangedListener)"))
        assertTrue(askSrc.contains("rules.removeRulesChangedListener(rulesChangedListener)"))
        assertTrue(askSrc.contains("RequestDecisionNotifier.addTimeGrantListener(timeGrantListener)"))
        assertTrue(askSrc.contains("RequestDecisionNotifier.removeTimeGrantListener(timeGrantListener)"))
        assertTrue(askSrc.contains("RequestReplyPolicy.resolveTimeRequestReply("))

        val repoSrc = locate("src/main/java/com/familyshield/agent/data/RuleRepository.kt").readText()
        val addBonusFn = repoSrc.substringAfter("fun addBonusMinutes(").substringBefore("/** Returns the bonus minutes granted today")
        assertTrue(addBonusFn.contains("notifyRulesChanged()"))
        assertTrue(repoSrc.contains("private fun notifyRulesChanged()"))
        // #1486 review (Ahmed): the server's cumulative bonusMinutesToday must never seed today's local bonus.
        assertFalse(repoSrc.contains("syncBonusMinutesFromServer"))
        assertFalse(repoSrc.contains("bonusMinutesToday = serverMinutes"))
        assertTrue(askSrc.contains("excludedDecisionKeys = pendingSeenDecisionKeys()"))
        assertTrue(askSrc.contains("RequestReplyPolicy.timeDecisionKeys("))
        assertTrue(askSrc.contains("activeRequestId = pendingRequestId()"))
        assertTrue(askSrc.contains("requestId = requestId,"))
        // #1486 review (Codex): retries reuse one attempt; it is cleared only when the request is answered.
        assertTrue(askSrc.contains("AskParentPolicy.attemptForSend("))
        assertTrue(askSrc.contains("current = sendAttempt,"))
        // #1486 review (Codex): a retry sends and records the attempt's own duration; the picker is locked to it.
        assertTrue(askSrc.contains("val normalized = attempt.minutes"))
        assertTrue(askSrc.contains("lockedMinutes = sendAttempt?.minutes,"))
        val screenSrc = locate("src/main/java/com/familyshield/agent/ui/request/AskParentScreen.kt").readText()
        assertTrue(screenSrc.contains("val effectiveMinutes = lockedMinutes ?: selectedMinutes"))
        assertEquals(2, Regex("onClick = \\{ if \\(lockedMinutes == null\\) selectedMinutes = option.minutes \\}").findAll(screenSrc).count())
        assertTrue(askSrc.contains("idempotencyToken = attempt.idempotencyToken,"))
        assertFalse(askSrc.contains("sessionIdempotencyToken"))
        assertEquals(2, Regex("sendState = AskSendState.IDLE\\s+sendAttempt = null").findAll(askSrc).count())

        val dispatcherSrc = locate("src/main/java/com/familyshield/agent/commands/CommandDispatcher.kt").readText()
        val bonusBranch = dispatcherSrc.substringAfter("\"bonus_time\" ->").substringBefore("\"wind_down\" ->")
        assertTrue(bonusBranch.contains("AskParentActivity.clearPendingRequest(context)"))
        assertTrue(bonusBranch.contains("RequestDecisionNotifier.notifyTimeGranted(mins)"))

        val en = loadStrings("src/main/res/values/strings.xml")
        val ar = loadStrings("src/main/res/values-ar/strings.xml")
        for (key in listOf(
            "c02_request_kept_blocked_title",
            "c02_request_kept_blocked_line",
            "c03_reply_granted_title",
            "c03_reply_granted_generic_title",
            "c03_reply_granted_line",
            "c03_reply_declined_title",
            "c03_reply_declined_line",
        )) {
            assertFalse("EN $key must not be blank", en[key].isNullOrBlank())
            assertFalse("AR $key must not be blank", ar[key].isNullOrBlank())
        }
    }

    private fun loadStrings(relativeToModule: String): Map<String, String> {
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(locate(relativeToModule))
        val nodes = doc.getElementsByTagName("string")
        return (0 until nodes.length)
            .map { nodes.item(it) as Element }
            .associate { it.getAttribute("name") to it.textContent }
    }

    private fun locate(relativeToModule: String): File {
        val working = File(System.getProperty("user.dir") ?: ".").absoluteFile
        return generateSequence(working) { it.parentFile }
            .flatMap { sequenceOf(File(it, relativeToModule), File(it, "app/$relativeToModule")) }
            .firstOrNull { it.isFile }
            ?: error("Could not find $relativeToModule from ${working.path}")
    }
}
