package com.familyshield.agent.social

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Each row names a mutant in the settled item 6 identity/visit contract that it kills. */
class ConversationIdentityTest {
    private fun node(
        text: String?,
        id: String,
        windowId: Int? = 7,
        editable: Boolean = false,
        focused: Boolean = false,
        rowKey: String? = null,
    ) = ConversationCapturePolicy.VisibleNode(
        text = text,
        viewIdResourceName = id,
        className = "android.widget.TextView",
        isEditable = editable,
        isFocused = focused,
        parentViewIdResourceName = if (rowKey == null) "" else "com.whatsapp:id/conversation_text_row",
        conversationRowKey = rowKey,
        windowId = windowId,
    )

    private fun header(title: String = "Saved Contact", windowId: Int? = 7) =
        node(title, "com.whatsapp:id/conversation_contact_name", windowId)

    private fun message(windowId: Int? = 7) =
        node("message", "com.whatsapp:id/message_text", windowId, rowKey = "row-1")

    private fun assess(
        identity: ConversationIdentity,
        nodes: List<ConversationCapturePolicy.VisibleNode> = listOf(header(), message()),
        directions: List<Direction?> = listOf(Direction.INBOUND),
        before: Long = 0,
        after: Long = 0,
        rereadHeader: String? = "Saved Contact",
        pairingGeneration: String? = "pairing-1",
    ) = identity.assess(
        packageId = "com.whatsapp",
        nodes = nodes,
        directions = directions,
        windowGenerationBefore = before,
        windowGenerationAfter = after,
        rereadHeader = rereadHeader,
        pairingGeneration = pairingGeneration,
    )

    @Test
    fun `certain saved chat gets stable opaque 22 character key`() {
        val identity = identity()
        val result = assess(identity)

        assertFalse(result.contactUncertain)
        assertEquals("Saved Contact", result.contact)
        assertNotNull(result.verifiedChatKey)
        assertEquals(22, result.verifiedChatKey!!.length)
        assertFalse(result.verifiedChatKey!!.contains("Saved Contact"))
    }

    @Test
    fun `duplicate header is uncertain and has no key`() {
        val result = assess(identity(), nodes = listOf(header(), header(), message()))

        assertTrue(result.contactUncertain)
        assertNull(result.verifiedChatKey)
    }

    @Test
    fun `window mismatch is uncertain and has no key`() {
        val result = assess(identity(), nodes = listOf(header(), message(windowId = 8)))

        assertTrue(result.contactUncertain)
        assertNull(result.verifiedChatKey)
    }

    @Test
    fun `header changing between reads has no key`() {
        val result = assess(identity(), rereadHeader = "Different Contact")

        assertTrue(result.contactUncertain)
        assertNull(result.verifiedChatKey)
    }

    @Test
    fun `window state change during walk has no key`() {
        val result = assess(identity(), before = 4, after = 5)

        assertTrue(result.contactUncertain)
        assertNull(result.verifiedChatKey)
    }

    @Test
    fun `search selection and unknown direction have no key but stay uncertain`() {
        val identity = identity()
        val search = node("", "com.whatsapp:id/search_input", editable = true, focused = true)
        val selection = node(null, "com.whatsapp:id/action_mode_bar")

        assertTrue(assess(identity, nodes = listOf(header(), message(), search)).contactUncertain)
        assertTrue(assess(identity, nodes = listOf(header(), message(), selection)).contactUncertain)
        assertTrue(assess(identity, directions = listOf(null)).contactUncertain)
        assertNull(assess(identity, directions = listOf(null)).verifiedChatKey)
    }

    @Test
    fun `unsaved number title is uncertain even when stable`() {
        val number = "+1 555 0100 2222"
        val result = assess(
            identity(),
            nodes = listOf(header(number), message()),
            rereadHeader = number,
        )

        assertTrue(result.contactUncertain)
        assertNull(result.verifiedChatKey)
    }

    @Test
    fun `same title in one visit has same key but a new visit changes it`() {
        val identity = identity()
        val first = assess(identity).verifiedChatKey
        val same = assess(identity).verifiedChatKey
        identity.onWindowStateChanged("com.whatsapp")
        val newVisit = assess(identity, before = 1, after = 1).verifiedChatKey

        assertEquals(first, same)
        assertNotEquals(first, newVisit)
    }

    @Test
    fun `title change and new pairing both change the key`() {
        val identity = identity()
        val first = assess(identity).verifiedChatKey
        val renamed = assess(
            identity,
            nodes = listOf(header("Renamed Contact"), message()),
            rereadHeader = "Renamed Contact",
        ).verifiedChatKey
        val repaired = assess(identity, pairingGeneration = "pairing-2").verifiedChatKey

        assertNotEquals(first, renamed)
        assertNotEquals(renamed, repaired)
    }

    @Test
    fun `missing pairing generation is uncertain and has no key`() {
        val result = assess(identity(), pairingGeneration = null)

        assertTrue(result.contactUncertain)
        assertNull(result.verifiedChatKey)
    }

    private fun identity(): ConversationIdentity {
        var seed = 0
        return ConversationIdentity(randomBytes = { size ->
            ByteArray(size) { seed++.toByte() }
        })
    }
}
