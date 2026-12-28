package com.familyshield.agent.enforcement

import com.familyshield.agent.network.dto.RequestDecisionDto
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * Verifies honest block-screen request states when a child's request cannot be sent (no queue,
 * reusing existing 7-language strings):
 * - WAITING ("Request sent to your parent") is entered ONLY after the HTTP call succeeds.
 * - Any failure enters FAILED, shows the existing failure sentence, and keeps the button retryable.
 * - Switching blocked apps (`onNewIntent` -> `onBlockChanged`) invalidates in-flight completions.
 *
 * Mutants:
 * - Setting `accessRequestState = AccessRequestUiState.WAITING` before `postInternalAlert` succeeds
 *   fails the wiring tests below.
 * - Letting a failed send transition to `WAITING` or latch `activeRequestId` fails the tracker tests.
 * - Dropping the generation guard fails the app-switch race test.
 * - Using `palette.danger` fails the calm-token check (and `LockAndBlockBrand829Test`).
 */
class BlockRequestSendTrackerTest {

    @Test
    fun `failure enters FAILED without latching WAITING or activeRequestId, and stays retryable`() {
        val tracker = BlockRequestSendTracker()
        assertEquals(AccessRequestUiState.IDLE, tracker.state)

        val firstToken = tracker.beginSend()
        assertNotNull(firstToken)
        assertEquals(AccessRequestUiState.SENDING, tracker.state)
        // Double-tap while in flight is ignored.
        assertNull(tracker.beginSend())

        assertTrue(tracker.onSendFailure(firstToken!!))
        assertEquals(AccessRequestUiState.FAILED, tracker.state)
        assertNull(tracker.activeRequestId)
        assertEquals(0L, tracker.activeRequestSentAtMs)

        // Child taps again once back online.
        val retryToken = tracker.beginSend()
        assertNotNull(retryToken)
        assertTrue(retryToken!! > firstToken)
        assertEquals(AccessRequestUiState.SENDING, tracker.state)

        // Stale failure from firstToken cannot overwrite the retry.
        assertFalse(tracker.onSendFailure(firstToken))
        assertEquals(AccessRequestUiState.SENDING, tracker.state)

        assertTrue(tracker.onSendSuccess(retryToken, "req-2", 1_798_444_800_000L))
        assertEquals(AccessRequestUiState.WAITING, tracker.state)
        assertEquals("req-2", tracker.activeRequestId)
        assertEquals(1_798_444_800_000L, tracker.activeRequestSentAtMs)
        // Already sent -> another tap does not re-send.
        assertNull(tracker.beginSend())
    }

    @Test
    fun `switching blocked apps invalidates an in-flight request so neither success nor failure clobbers the new screen`() {
        val tracker = BlockRequestSendTracker()
        val oldToken = tracker.beginSend()!!
        assertEquals(AccessRequestUiState.SENDING, tracker.state)

        // BlockActivity reused via singleTask onNewIntent for a different app.
        tracker.onBlockChanged()
        assertEquals(AccessRequestUiState.IDLE, tracker.state)
        assertNull(tracker.activeRequestId)

        assertFalse(tracker.onSendSuccess(oldToken, "req-old", 1_798_444_800_000L))
        assertFalse(tracker.onSendFailure(oldToken))
        assertEquals(AccessRequestUiState.IDLE, tracker.state)
        assertNull(tracker.activeRequestId)
    }

    @Test
    fun `RequestReplyPolicy keeps SENDING and FAILED unchanged even when kept_blocked decisions exist`() {
        val decisions = listOf(
            RequestDecisionDto(
                requestType = "access",
                decision = "kept_blocked",
                packageId = "com.example.game",
                requestId = "req-1",
                resolvedAt = "2026-12-28T09:00:00Z",
            ),
        )
        for (state in listOf(AccessRequestUiState.SENDING, AccessRequestUiState.FAILED)) {
            assertEquals(
                state,
                RequestReplyPolicy.resolveAccessRequestState(
                    currentState = state,
                    activePackageId = "com.example.game",
                    activeRequestId = "req-1",
                    requestSentAtMs = 1_798_444_000_000L,
                    decisions = decisions,
                ),
            )
        }
    }

    @Test
    fun `explicit DENIED after WAITING prevents further sends until block changes`() {
        val tracker = BlockRequestSendTracker()
        val token = tracker.beginSend()!!
        assertTrue(tracker.onSendSuccess(token, "req-deny", 1_798_444_800_000L))
        assertTrue(tracker.onDecisionResolved(AccessRequestUiState.DENIED))
        assertEquals(AccessRequestUiState.DENIED, tracker.state)
        assertNull(tracker.beginSend())

        tracker.onBlockChanged()
        assertEquals(AccessRequestUiState.IDLE, tracker.state)
        assertNotNull(tracker.beginSend())
    }

    @Test
    fun `BlockActivity never optimistically enters WAITING before postInternalAlert succeeds`() {
        val activity = sourceFile("app/src/main/java/com/familyshield/agent/enforcement/BlockActivity.kt")
        val legacy = activity.substringAfter("private fun requestAccess(")
            .substringBefore("private fun sendChildRequest(")
        val c02 = activity.substringAfter("private fun sendChildRequest(")
            .substringBefore("private fun openStillOpenTarget(")
        val fallbackUi = activity.substringAfter("private fun BlockScreen(")

        for ((name, body) in listOf("requestAccess" to legacy, "sendChildRequest" to c02)) {
            assertFalse("$name must not set WAITING directly before HTTP succeeds", body.contains("AccessRequestUiState.WAITING"))
            assertTrue("$name must guard via requestTracker.beginSend()", body.contains("requestTracker.beginSend()"))
            assertTrue("$name must record success via requestTracker.onSendSuccess", body.contains("requestTracker.onSendSuccess("))
            assertTrue("$name must record failure via requestTracker.onSendFailure", body.contains("requestTracker.onSendFailure("))
            assertTrue("$name must guard unpaired/paused sends", body.contains("isSignAndUploadAllowed()") && body.contains("consent.isPaused()"))
        }

        assertTrue("buildC02Copy must reuse existing c01_request_failed", activity.contains("R.string.c01_request_failed"))
        assertTrue("buildC02Copy must reuse existing c03_sending", activity.contains("R.string.c03_sending"))
        assertFalse("legacy BlockScreen must not optimistically set local sent = true", fallbackUi.contains("sent = true"))
        assertTrue("legacy BlockScreen must render c01_request_failed on FAILED", fallbackUi.contains("R.string.c01_request_failed"))
    }

    @Test
    fun `BlockedAppScreen renders calm failure banner and stays retryable without red danger tokens`() {
        val screen = sourceFile("app/src/main/java/com/familyshield/agent/ui/block/BlockedAppScreen.kt")
        assertTrue("BlockedAppScreen must handle FAILED state", screen.contains("AccessRequestUiState.FAILED"))
        assertTrue("BlockedAppScreen must handle SENDING state", screen.contains("AccessRequestUiState.SENDING"))
        assertTrue("BlockedAppScreen must render copy.requestFailedLine", screen.contains("copy.requestFailedLine"))
        assertTrue("BlockedAppScreen must disable primary button only while SENDING", screen.contains("enabled = !isSending"))
        assertFalse("BlockedAppScreen must never use palette.danger", screen.contains("palette.danger"))
    }

    @Test
    fun `existing c01_request_failed and c03_sending strings exist in all seven child-android locales`() {
        val locales = listOf("values", "values-ar", "values-fr", "values-in", "values-ms", "values-tr", "values-ur")
        for (loc in locales) {
            val map = parseStrings("app/src/main/res/$loc/strings.xml")
            assertFalse("$loc missing c01_request_failed", map["c01_request_failed"].isNullOrBlank())
            assertFalse("$loc missing c03_sending", map["c03_sending"].isNullOrBlank())
        }
    }

    private fun parseStrings(relative: String): Map<String, String> {
        val file = locateFile(relative)
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(file)
        val nodes = doc.getElementsByTagName("string")
        val out = mutableMapOf<String, String>()
        for (i in 0 until nodes.length) {
            val el = nodes.item(i) as? Element ?: continue
            out[el.getAttribute("name")] = el.textContent
        }
        return out
    }

    private fun sourceFile(relative: String): String = locateFile(relative).readText()

    private fun locateFile(relative: String): File {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
