package com.familyshield.agent.social

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * #1305 item 6 (Karim 29 Nov): the WhatsApp top-bar title names the chat; an uncertain read never drops a
 * line but marks it `contactUncertain` and gives it no context key. Each test names the mutant it kills.
 */
class ChatIdentityTest {
    private val pkg = "com.whatsapp"

    private fun node(
        text: String?,
        id: String,
        windowId: Int = 7,
        editable: Boolean = false,
        parent: String = "",
    ) = ConversationCapturePolicy.VisibleNode(
        text = text,
        viewIdResourceName = "$pkg:id/$id",
        className = "android.widget.TextView",
        isEditable = editable,
        isFocused = false,
        parentViewIdResourceName = if (parent.isEmpty()) "" else "$pkg:id/$parent",
        windowId = windowId,
    )

    private fun snapshot(
        title: String? = "Alex Rivera",
        headerWindow: Int = 7,
        rowWindow: Int = 7,
        extraHeaders: Int = 0,
        extra: List<ConversationCapturePolicy.VisibleNode> = emptyList(),
    ): ConversationCapturePolicy.Conversation? {
        val nodes = buildList {
            add(node(title, "conversation_contact_name", headerWindow))
            repeat(extraHeaders) { add(node("Other chat", "conversation_contact_name", headerWindow)) }
            add(node(null, "conversation_text_row", rowWindow))
            add(node("hello there", "message_text", rowWindow, parent = "conversation_text_row"))
            addAll(extra)
        }
        return ConversationCapturePolicy.parse(nodes, pkg)
    }

    private fun certain(conversation: ConversationCapturePolicy.Conversation?, reread: List<String?> = listOf("Alex Rivera"), before: Long = 3, after: Long = 3) =
        ChatIdentityCheck.isCertain(conversation!!, reread, before, after)

    @Test
    fun `one header in the rows' window with a stable reread is certain`() {
        assertTrue(certain(snapshot()))
    }

    @Test
    fun `two header nodes are uncertain (mutant - headers firstOrNull instead of singleOrNull)`() {
        assertFalse(snapshot(extraHeaders = 1)!!.identityCertain)
    }

    @Test
    fun `a row in another window is uncertain (mutant - windowId check removed)`() {
        assertFalse(snapshot(rowWindow = 9)!!.identityCertain)
    }

    @Test
    fun `in-chat search is uncertain (mutant - search mode check removed)`() {
        assertFalse(snapshot(extra = listOf(node("", "search_src_text", editable = true)))!!.identityCertain)
    }

    @Test
    fun `selection mode is uncertain (mutant - action mode check removed)`() {
        assertFalse(snapshot(extra = listOf(node(null, "action_mode_bar")))!!.identityCertain)
    }

    @Test
    fun `an unsaved phone number title is uncertain, a name with digits is not`() {
        assertFalse(snapshot(title = "+971 50 123 4567")!!.identityCertain)
        assertFalse(snapshot(title = "‪+44 7700 900123‬")!!.identityCertain)
        assertTrue(snapshot(title = "Class 7B 2026")!!.identityCertain)
    }

    @Test
    fun `header changing between reads is uncertain (mutant - reread ignored)`() {
        assertFalse(certain(snapshot(), reread = listOf("Someone else")))
        assertFalse(certain(snapshot(), reread = emptyList()))
        assertFalse(certain(snapshot(), reread = listOf("Alex Rivera", "Alex Rivera")))
    }

    @Test
    fun `a window change during the walk is uncertain (mutant - generation compare removed)`() {
        assertFalse(certain(snapshot(), before = 3, after = 4))
    }

    @Test
    fun `an uncertain snapshot still parses its lines so they are queued, not dropped`() {
        val conversation = snapshot(extraHeaders = 1)!!
        assertEquals(listOf("hello there"), conversation.messages)
    }

    @Test
    fun `same title in the same visit keeps one key, a new visit gets a new key`() {
        val identity = ChatIdentity { ByteArray(32) { 1 } }
        val first = identity.keyFor(pkg, "Alex Rivera", 3)
        assertEquals(first, identity.keyFor(pkg, "Alex Rivera", 3))
        // Mutant - visit epoch not part of the key: a re-entered chat would join the old scope.
        assertNotEquals(first, identity.keyFor(pkg, "Alex Rivera", 4))
    }

    @Test
    fun `two chats with the same title never share a key across a switch`() {
        val identity = ChatIdentity { ByteArray(32) { 2 } }
        val chatA = identity.keyFor(pkg, "Sam", 1)
        identity.keyFor(pkg, "Group X", 2)
        val chatBSameName = identity.keyFor(pkg, "Sam", 3)
        assertNotEquals(chatA, chatBSameName)
    }

    @Test
    fun `an uncertain read in between starts a new visit (mutant - breakVisit no-op)`() {
        val identity = ChatIdentity { ByteArray(32) { 3 } }
        val before = identity.keyFor(pkg, "Alex Rivera", 5)
        identity.breakVisit(pkg)
        assertNotEquals(before, identity.keyFor(pkg, "Alex Rivera", 5))
    }

    @Test
    fun `reset drops the secret so a re-pair gives a different key`() {
        var seed: Byte = 4
        val identity = ChatIdentity { ByteArray(32) { seed } }
        val before = identity.keyFor(pkg, "Alex Rivera", 1)
        identity.reset()
        seed = 5
        assertNotEquals(before, identity.keyFor(pkg, "Alex Rivera", 1))
    }

    @Test
    fun `key is fixed length hex and never contains the title`() {
        val identity = ChatIdentity { ByteArray(32) { 6 } }
        val key = identity.keyFor(pkg, "abc", 1)
        assertEquals(ChatIdentity.KEY_LENGTH, key.length)
        assertTrue(key.all { it in '0'..'9' || it in 'a'..'f' })
        assertFalse(key.contains("abc"))
    }

    @Test
    fun `SocialCapture queues uncertain lines with the flag and gives them no context key`() {
        val source = File("src/main/java/com/familyshield/agent/social/SocialCapture.kt").readText()
        assertTrue(source.contains("contactUncertain = !certain"))
        assertTrue(source.contains("chatIdentity.breakVisit(pkg)"))
        assertTrue(source.contains("verifiedChatKey = verifiedChatKey"))
        val window = source.indexOf("TYPE_WINDOW_STATE_CHANGED")
        val debounce = source.indexOf("SocialHeuristics.shouldCapture")
        assertTrue("window generation must bump before the debounce", window in 0 until debounce)
        assertTrue(source.contains("chatIdentity.reset()"))
    }

    @Test
    fun `queued rows carry the flag and direction to the wire, and the room migration adds both columns`() {
        val queue = File("src/main/java/com/familyshield/agent/social/SocialScanQueue.kt").readText()
        assertTrue(queue.contains("contactUncertain = row.contactUncertain.takeIf { it }"))
        assertTrue(queue.contains("direction = row.direction"))
        val db = File("src/main/java/com/familyshield/agent/data/db/FamilyShieldDatabase.kt").readText()
        assertTrue(db.contains("version = 5"))
        assertTrue(db.contains("ADD COLUMN `contactUncertain` INTEGER NOT NULL DEFAULT 0"))
        val storage = File("src/main/java/com/familyshield/agent/di/StorageModule.kt").readText()
        assertTrue(storage.contains("FamilyShieldDatabase.MIGRATION_4_5"))
    }
}
