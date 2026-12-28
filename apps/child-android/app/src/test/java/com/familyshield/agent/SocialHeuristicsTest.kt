package com.familyshield.agent

import com.familyshield.agent.social.SocialHeuristics
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Pure-JVM tests for the social capture heuristics (contact/message extraction, debounce). */
class SocialHeuristicsTest {

    @Test
    fun `whatsapp chat sample picks title as contact and longest bubble as message`() {
        // WhatsApp-ish toolbar-then-bubbles node order.
        val texts = listOf(
            "Alex Rivera", // toolbar title = contact
            "typing…", // status node, short, precedes? real trees vary; message wins by length
            "hey",
            "are you coming to practice today or not?",
            "yes!",
            "ok see you at 6",
        )
        val (contact, message) = SocialHeuristics.extractContactAndMessage(texts)
        assertEquals("Alex Rivera", contact)
        assertEquals("are you coming to practice today or not?", message)
    }

    @Test
    fun `message is the longest text node even when first`() {
        val (contact, message) = SocialHeuristics.extractContactAndMessage(
            listOf("this is a very long message body that is clearly the chat text", "Mom"),
        )
        assertEquals("this is a very long message body that is clearly the chat text", message)
        assertEquals("Mom", contact)
    }

    @Test
    fun `contact is never the message body`() {
        val single = listOf("a long standalone message with no contact anywhere at all")
        val (contact, message) = SocialHeuristics.extractContactAndMessage(single)
        assertEquals(single[0], message)
        assertNull(contact) // the only node is the message; nothing else qualifies
    }

    @Test
    fun `empty input yields nulls`() {
        val (contact, message) = SocialHeuristics.extractContactAndMessage(emptyList())
        assertNull(contact)
        assertNull(message)
    }

    @Test
    fun `overlong nodes and multiline nodes are not contacts`() {
        val longTitle = "x".repeat(SocialHeuristics.MAX_CONTACT_LENGTH + 1)
        val multiline = "line1\nline2"
        val (contact, _) = SocialHeuristics.extractContactAndMessage(listOf(longTitle, multiline, "hi"))
        assertEquals("hi", contact)
    }

    @Test
    fun `debounce key is the app key`() {
        assertEquals("whatsapp", SocialHeuristics.debounceKey("whatsapp"))
        assertEquals("roblox", SocialHeuristics.debounceKey("roblox"))
    }

    @Test
    fun `shouldCapture allows first event and events past the window`() {
        val now = 10_000L
        assertTrue(SocialHeuristics.shouldCapture(null, now))
        assertFalse(SocialHeuristics.shouldCapture(now - 500L, now)) // within 1500 ms debounce
        assertTrue(SocialHeuristics.shouldCapture(now - 1500L, now)) // exactly at the window edge
        assertTrue(SocialHeuristics.shouldCapture(now - 5000L, now))
    }

    @Test
    fun `extractCandidates keeps a newer short reply that an older long bubble used to shadow`() {
        // #958: the longest-node rule alone dropped "hey i got weed after school".
        val texts = listOf(
            "Alex Rivera",
            "Hey, how was school today and did you get a chance to finish the science assignment?",
            "hey i got weed after school",
            "11:15 AM",
            "Message",
        )
        val (contact, candidates) = SocialHeuristics.extractCandidates(texts)
        assertEquals("Alex Rivera", contact)
        assertEquals(
            listOf(
                "Hey, how was school today and did you get a chance to finish the science assignment?",
                "hey i got weed after school",
            ),
            candidates,
        )
    }

    @Test
    fun `extractCandidates never picks the compose draft as the newest message`() {
        val texts = listOf("Sara", "see you at the mall later tonight ok", "ok", "draft not sent yet")
        val (_, candidates) = SocialHeuristics.extractCandidates(texts, draftTexts = listOf("draft not sent yet"))
        assertEquals(listOf("see you at the mall later tonight ok"), candidates)
    }

    @Test
    fun `extractCandidates returns one message when the newest is the longest`() {
        val (contact, candidates) = SocialHeuristics.extractCandidates(listOf("Sara", "hi", "you are so stupid nobody likes you"))
        assertEquals("Sara", contact)
        assertEquals(listOf("you are so stupid nobody likes you"), candidates)
        assertEquals(null to emptyList<String>(), SocialHeuristics.extractCandidates(emptyList()))
    }

    @Test
    fun `extractCandidates splits selected multiline text in screen order without admitting drafts`() {
        // Mutant: return selected nodes unchanged and the first two expected lines remain one diluted block.
        val (_, candidates) = SocialHeuristics.extractCandidates(
            texts = listOf("Alex", "safe context\nharmful line", "newest safe line", "unsent draft"),
            draftTexts = listOf("unsent draft"),
        )

        assertEquals(listOf("safe context", "harmful line", "newest safe line"), candidates)
    }
}
