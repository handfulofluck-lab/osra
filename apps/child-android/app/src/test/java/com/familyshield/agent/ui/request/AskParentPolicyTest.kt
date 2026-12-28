package com.familyshield.agent.ui.request

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Issue #1179 (C-03 Ask a parent): pure JVM tests covering G2/G3 (whole-day screen time only,
 * 15/30 min only — never 60), #1185 (no child note field), idempotency dedupe key, single-pending
 * & send-failure retry guards, F7 adult-name formatting (incl. 4+ fallback), real launch entry
 * point from C-02 `BlockActivity`, `NoActionBar` manifest theme, LTR numeric isolation, and EN/AR parity.
 */
class AskParentPolicyTest {

    @Test
    fun `15, 30, and 60 minutes are allowed and unsupported durations default safely to 15 (#1577)`() {
        // Mutant: removing 60 from ALLOWED_MINUTES makes normalizeMinutes(60) return 15;
        // allowing 45 makes normalizeMinutes(45) return 45 instead of 15.
        assertEquals(listOf(15, 30, 60), AskParentPolicy.ALLOWED_MINUTES)
        assertEquals(15, AskParentPolicy.normalizeMinutes(15))
        assertEquals(30, AskParentPolicy.normalizeMinutes(30))
        assertEquals(60, AskParentPolicy.normalizeMinutes(60))
        assertEquals(15, AskParentPolicy.normalizeMinutes(45))
        assertEquals(15, AskParentPolicy.normalizeMinutes(-5))
        val payload60 = AskParentPolicy.buildTimeRequest(requestedMinutes = 60, idempotencyToken = "tok-60")
        assertEquals("60", payload60.metadata["minutes"])
        assertEquals("time", payload60.metadata["requestType"])
        assertEquals("daily_limit", payload60.metadata["reason"])
    }

    @Test
    fun `buildTimeRequest emits exact G2 wire metadata with idempotent dedupe key and no note`() {
        val payload = AskParentPolicy.buildTimeRequest(requestedMinutes = 30, idempotencyToken = "abc-123")
        assertEquals("time", payload.metadata["requestType"])
        assertEquals("30", payload.metadata["minutes"])
        assertEquals("daily_limit", payload.metadata["reason"])
        assertNull("No child note metadata allowed (#1185)", payload.metadata["note"])
        assertNull("No per-app scope in this cut (G3)", payload.metadata["scope"])
        assertEquals("child_time_request:abc-123", payload.dedupeKey)
    }

    @Test
    fun `a retry of the same send keeps one identity and a new request rotates it (#1486)`() {
        var n = 0
        val ids = { "id-${++n}" }
        val first = AskParentPolicy.attemptForSend(current = null, requestedMinutes = 15, seenDecisionKeys = setOf("old"), newId = ids)
        val retry = AskParentPolicy.attemptForSend(current = first, requestedMinutes = 15, seenDecisionKeys = setOf("old", "late"), newId = ids)
        assertEquals(first, retry)
        val firstPayload = AskParentPolicy.buildTimeRequest(15, first.idempotencyToken, first.requestId)
        val retryPayload = AskParentPolicy.buildTimeRequest(15, retry.idempotencyToken, retry.requestId)
        assertEquals(firstPayload.dedupeKey, retryPayload.dedupeKey)
        assertEquals(firstPayload.metadata["requestId"], retryPayload.metadata["requestId"])

        val next = AskParentPolicy.attemptForSend(current = null, requestedMinutes = 30, seenDecisionKeys = setOf("old", "late"), newId = ids)
        assertNotEquals(first.requestId, next.requestId)
        assertNotEquals(first.idempotencyToken, next.idempotencyToken)
        assertEquals(setOf("old", "late"), next.seenDecisionKeys)
        assertEquals(30, next.minutes)
    }

    @Test
    fun `a +15 send whose response is lost cannot be retried as +30 (#1486)`() {
        var n = 0
        val ids = { "id-${++n}" }
        val first = AskParentPolicy.attemptForSend(current = null, requestedMinutes = 15, seenDecisionKeys = emptySet(), newId = ids)
        // POST stored on the server, response lost -> FAILED; the child then taps +30 and Send.
        val retry = AskParentPolicy.attemptForSend(current = first, requestedMinutes = 30, seenDecisionKeys = emptySet(), newId = ids)
        assertEquals(15, retry.minutes)
        assertEquals(first.requestId, retry.requestId)
        val firstPayload = AskParentPolicy.buildTimeRequest(first.minutes, first.idempotencyToken, first.requestId)
        val retryPayload = AskParentPolicy.buildTimeRequest(retry.minutes, retry.idempotencyToken, retry.requestId)
        assertEquals(firstPayload, retryPayload)
        assertEquals("15", retryPayload.metadata["minutes"])
    }

    @Test
    fun `buildTimeRequest carries the per-send requestId so C-03 matches only its own reply (#1486)`() {
        val withId = AskParentPolicy.buildTimeRequest(requestedMinutes = 15, idempotencyToken = "abc-123", requestId = "req-1")
        assertEquals("req-1", withId.metadata["requestId"])
        assertEquals("time", withId.metadata["requestType"])
        val withoutId = AskParentPolicy.buildTimeRequest(requestedMinutes = 15, idempotencyToken = "abc-123")
        assertNull(withoutId.metadata["requestId"])
    }

    @Test
    fun `canSend enforces daily limit, single pending request, and allows retry after send failure`() {
        assertTrue(AskParentPolicy.canSend(hasDailyLimit = true, hasPendingWaiting = false, isSending = false))
        assertFalse(AskParentPolicy.canSend(hasDailyLimit = false, hasPendingWaiting = false, isSending = false))
        assertFalse(AskParentPolicy.canSend(hasDailyLimit = true, hasPendingWaiting = true, isSending = false))
        assertFalse(AskParentPolicy.canSend(hasDailyLimit = true, hasPendingWaiting = false, isSending = true))
        // After a failed POST, hasPendingWaiting stays false and isSending returns to false -> retryable.
        assertEquals(listOf(AskSendState.IDLE, AskSendState.SENDING, AskSendState.SENT, AskSendState.FAILED), AskSendState.values().toList())
    }

    @Test
    fun `formatAdults matches Arabic Bureau 7191839045 rules and uses generic fallback for 4+ adults`() {
        assertEquals("أهلي", AskParentPolicy.formatAdults(emptyList(), "أهلي", isArabic = true))
        assertEquals(
            "\u2068سارة\u2069 و\u2068عمر\u2069",
            AskParentPolicy.formatAdults(listOf("سارة", "عمر"), "أهلي", isArabic = true),
        )
        assertEquals(
            "أهلي",
            AskParentPolicy.formatAdults(listOf("سارة", "عمر", "خالد", "نور"), "أهلي", isArabic = true),
        )
        assertEquals(
            "\u2068Sarah\u2069 and \u2068Omar\u2069",
            AskParentPolicy.formatAdults(listOf("Sarah", "Omar"), "my parents", isArabic = false),
        )
        assertEquals(
            "my parents",
            AskParentPolicy.formatAdults(listOf("Sarah", "Omar", "Khaled", "Noor"), "my parents", isArabic = false),
        )
    }

    @Test
    fun `C-03 wiring pins launch path from BlockActivity, NoActionBar theme, post-success persistence, LTR minutes, and EN-AR parity`() {
        val root = findAppSrcRoot()
        val screen = File(root, "java/com/familyshield/agent/ui/request/AskParentScreen.kt").readText()
        val activity = File(root, "java/com/familyshield/agent/ui/request/AskParentActivity.kt").readText()
        val blockActivity = File(root, "java/com/familyshield/agent/enforcement/BlockActivity.kt").readText()
        val settings = File(root, "java/com/familyshield/agent/data/AgentSettings.kt").readText()
        val manifest = File(root, "AndroidManifest.xml").readText()
        val enStrings = File(root, "res/values/strings.xml").readText()
        val arStrings = File(root, "res/values-ar/strings.xml").readText()

        // No note TextField (#1185) and no red danger CTA.
        assertFalse("C-03 must not include a child note TextField (#1185)", screen.contains("TextField"))
        assertFalse("C-03 must not use danger red tokens", screen.contains("palette.danger"))

        // Finding 1 (K31): C-03 must have a real launch path from C-02 BlockActivity.
        assertTrue(
            "BlockActivity must launch AskParentActivity for daily-limit time requests",
            blockActivity.contains("AskParentActivity.intent("),
        )

        // Finding 5 (K31): assert NoActionBar inside the exact AskParentActivity manifest declaration.
        val askActivityTag = manifest
            .substringAfter("android:name=\".ui.request.AskParentActivity\"")
            .substringBefore("/>")
        assertTrue(
            "AskParentActivity manifest declaration must set Theme.Material.NoActionBar",
            askActivityTag.contains("android:theme=\"@android:style/Theme.Material.NoActionBar\""),
        )

        // Finding 3 (K31): recordPendingRequest runs ONLY inside result.onSuccess, never before POST,
        // and failures transition to AskSendState.FAILED; clearPendingRequest is wired for expiry and unpair.
        val sendFn = activity.substringAfter("private fun sendRequest(").substringBefore("private fun prefs()")
        val onSuccessIdx = sendFn.indexOf(".onSuccess")
        val recordIdx = sendFn.indexOf("recordPendingRequest(")
        val onFailureIdx = sendFn.indexOf(".onFailure")
        assertTrue("recordPendingRequest must run only after result.onSuccess", onSuccessIdx >= 0 && recordIdx > onSuccessIdx && recordIdx < onFailureIdx)
        assertTrue("Failed POST must enter AskSendState.FAILED", sendFn.contains("AskSendState.FAILED"))
        assertTrue("AskParentActivity must expose clearPendingRequest", activity.contains("fun clearPendingRequest("))
        assertTrue("AgentSettings.clearPairing must clear C-03 pending request prefs", settings.contains("AskParentActivity.clearPendingRequest(context)"))

        // Finding 4 (K31): minutes in preview and pending title are wrapped with ltrIsolate.
        assertTrue(activity.contains("AskParentPolicy.ltrIsolate(\"15\")"))
        assertTrue(activity.contains("AskParentPolicy.ltrIsolate(\"30\")"))
        assertTrue(activity.contains("AskParentPolicy.ltrIsolate((pendingMinutes ?: 15).toString())"))

        // UI/UX Bureau #1196 B1 + B2: no native title bar and footer clears system navigation/gesture bar.
        assertTrue(activity.contains("FEATURE_NO_TITLE"))
        assertTrue(screen.contains("navigationBarsPadding()"))

        for (key in listOf(
            "c03_title",
            "c03_question_label",
            "c03_option_15_amount",
            "c03_option_30_amount",
            "c03_option_60_amount",
            "c03_preview_sentence",
            "c03_preview_sentence_1h",
            "c03_pending_title_1h",
            "c03_goes_to",
            "c03_send_request",
            "c03_send_failed",
            "c03_waiting_reply",
            "c03_footer_honest",
        )) {
            assertTrue("EN strings missing $key", enStrings.contains("name=\"$key\""))
            assertTrue("AR strings missing $key", arStrings.contains("name=\"$key\""))
        }
        assertTrue(arStrings.contains("أطلب من %1\$s"))
        assertTrue(arStrings.contains("سيصل طلبك إلى %1\$s"))
        assertTrue(arStrings.contains("بانتظار الرد"))
        assertTrue(arStrings.contains("إرسال الطلب"))

        // U84 (#650): small chip labels ("Selected", "A little more", "More time") removed in both locales;
        // chosen chip uses outline/fill + check icon + TalkBack selected semantics.
        for (removedKey in listOf("c03_selected_badge", "c03_option_15_eyebrow", "c03_option_30_eyebrow")) {
            assertFalse("U84: EN strings must remove unused $removedKey", enStrings.contains("name=\"$removedKey\""))
            assertFalse("U84: AR strings must remove unused $removedKey", arStrings.contains("name=\"$removedKey\""))
        }
        assertTrue("U84: check icon drawable must exist", File(root, "res/drawable/ic_check_24.xml").isFile)
        val tileFn = screen.substringAfter("internal fun DurationTile(")
        assertTrue("U84: DurationTile must use durationTilePresentation(selected)", tileFn.contains("durationTilePresentation(selected)"))
        assertTrue("U84: DurationTile must use Modifier.selectable for TalkBack", tileFn.contains(".selectable("))
        assertTrue("U84: DurationTile must show ic_check_24 when selected", tileFn.contains("R.drawable.ic_check_24"))
        assertTrue("U84: check icon must be decorative (contentDescription = null)", tileFn.contains("contentDescription = null"))
        assertTrue("U84: check icon must keep palette.primary tint", tileFn.contains("tint = palette.primary"))
        assertEquals("U102: check icon size constant must be 20 sp", 20, DURATION_CHECK_ICON_SIZE_SP)
        assertTrue(
            "U102: check icon must scale with font size via LocalDensity sp.toDp()",
            tileFn.contains("with(LocalDensity.current)") && tileFn.contains("DURATION_CHECK_ICON_SIZE_SP.sp.toDp()"),
        )
        assertFalse(
            "U102: check icon must not use a fixed dp size",
            Regex("""Modifier\.size\(\s*\d+\.dp\s*\)""").containsMatchIn(tileFn),
        )
        assertFalse("U84: DurationTile must not render selectedBadge or eyebrow text", tileFn.contains("selectedBadge") || tileFn.contains("eyebrow"))
        assertTrue("U84: options group must use selectableGroup()", screen.contains(".selectableGroup()"))
    }

    @Test
    fun `U84 durationTilePresentation toggles check icon and TalkBack selected semantics together`() {
        assertEquals(
            DurationTilePresentation(showCheckIcon = true, announceSelected = true),
            durationTilePresentation(selected = true),
        )
        assertEquals(
            DurationTilePresentation(showCheckIcon = false, announceSelected = false),
            durationTilePresentation(selected = false),
        )
    }

    private fun findAppSrcRoot(): File {
        var dir = File(System.getProperty("user.dir") ?: ".")
        repeat(5) {
            val candidate = File(dir, "src/main")
            if (candidate.isDirectory) return candidate
            val nested = File(dir, "app/src/main")
            if (nested.isDirectory) return nested
            dir = dir.parentFile ?: return candidate
        }
        return File("src/main")
    }
}
