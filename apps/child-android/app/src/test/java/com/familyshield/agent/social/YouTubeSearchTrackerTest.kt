package com.familyshield.agent.social

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** #1305 item 4: one search per query from the YouTube app field, never one per keystroke. */
class YouTubeSearchTrackerTest {

    @Test
    fun `keystrokes are drafts and only the last one is sent when the field goes`() {
        val t = YouTubeSearchTracker()
        for (draft in listOf("f", "fo", "foot", "football", "football skills")) t.onFieldText(draft)
        assertEquals("football skills", t.onFieldGone(nowMs = 1_000, visible = listOf("football skills")))
        assertNull("the draft is consumed", t.onFieldGone(nowMs = 1_001, visible = listOf("football skills")))
    }

    @Test
    fun `no draft means nothing is sent`() {
        assertNull(YouTubeSearchTracker().onFieldGone(nowMs = 0))
    }

    @Test
    fun `a cleared field drops the draft`() {
        val t = YouTubeSearchTracker()
        t.onFieldText("vape")
        t.onFieldText(null)
        assertFalse(t.hasDraft())
        assertNull(t.onFieldGone(nowMs = 0))
    }

    @Test
    fun `a tapped suggestion that extends the draft wins over the typed prefix`() {
        val t = YouTubeSearchTracker()
        t.onFieldText("footb")
        val sent = t.onFieldGone(nowMs = 0, visible = listOf("football skills tutorial", "football skills", "Search"))
        assertEquals("the shortest reading that starts with the draft", "football skills", sent)
    }

    @Test
    fun `an abandoned draft is never sent - nothing on the next screen echoes it`() {
        // osra#1331 (Codex): one submitted search, zero events for a typed-then-abandoned draft.
        val t = YouTubeSearchTracker()
        t.onFieldText("how to buy a vape")
        assertNull("back to the home feed", t.onFieldGone(nowMs = 0, visible = listOf("Top Minecraft builds", "vape")))
        t.onFieldText("how to buy a vape")
        assertNull("left YouTube: no next screen", t.onFieldGone(nowMs = 1))
    }

    @Test
    fun `the results bar echoing the draft, in any case, confirms the submission`() {
        val t = YouTubeSearchTracker()
        t.onFieldText("minecraft tips")
        assertEquals("minecraft tips", t.onFieldGone(nowMs = 0, visible = listOf("Top Minecraft builds", "Minecraft Tips")))
    }

    @Test
    fun `a one-letter draft is not a search`() {
        val t = YouTubeSearchTracker()
        t.onFieldText("a")
        assertNull(t.onFieldGone(nowMs = 0, visible = listOf("a")))
    }

    @Test
    fun `the same query twice within ten minutes is sent once, and again after`() {
        val t = YouTubeSearchTracker()
        val bar = listOf("minecraft tips")
        t.onFieldText("minecraft tips")
        assertEquals("minecraft tips", t.onFieldGone(nowMs = 0, visible = bar))
        t.onFieldText("Minecraft Tips")
        assertNull("case does not make it new", t.onFieldGone(nowMs = 60_000, visible = bar))
        t.onFieldText("minecraft tips")
        assertEquals("minecraft tips", t.onFieldGone(nowMs = YouTubeSearchTracker.DEDUPE_WINDOW_MS + 1, visible = bar))
    }

    @Test
    fun `a browser address repainting the same results page is accepted once`() {
        val t = YouTubeSearchTracker()
        assertTrue(t.accept("minecraft tips", 0))
        assertFalse(t.accept("minecraft tips", 750))
        assertTrue(t.accept("football skills", 1_500))
    }

    @Test
    fun `clear drops a waiting draft so nothing typed before a pause leaves later`() {
        val t = YouTubeSearchTracker()
        t.onFieldText("how to buy a vape")
        t.clear()
        assertNull(t.onFieldGone(nowMs = 0, visible = listOf("how to buy a vape")))
    }
}
