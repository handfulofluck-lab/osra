package com.familyshield.agent.social

import java.io.File
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class PersistentCaptureStateTest {
    private fun signer(key: String) = CaptureHmac { value ->
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key.toByteArray(StandardCharsets.UTF_8), "HmacSHA256"))
        mac.doFinal(value.toByteArray(StandardCharsets.UTF_8)).joinToString("") { "%02x".format(it) }
    }

    private fun store(nowMs: Long = 10_000_000L): Pair<File, ConversationCaptureFileStore> {
        val directory = Files.createTempDirectory("capture-state-test").toFile()
        val file = File(directory, "state.bin")
        return file to ConversationCaptureFileStore(file, clock = { nowMs })
    }

    private fun state(
        key: String,
        touchedAtMs: Long,
        historySize: Int = 1,
    ) = CaptureConversationState(
        key = key,
        signatures = linkedSetOf("p-$key"),
        nextOccurrenceId = 7L,
        touchedAtMs = touchedAtMs,
        lastVisible = listOf("m-$key"),
        history = List(historySize) { index -> if (index % 17 == 0) null else "h-$key-$index" },
        tailItemCount = 11,
    )

    @Test
    fun `keyed HMAC is deterministic and domain and key separated`() {
        val first = signer("test-key-a")
        val second = signer("test-key-b")

        assertEquals(first.sign("M\u0000same words"), first.sign("M\u0000same words"))
        assertFalse(first.sign("M\u0000same words") == first.sign("C\u0000same words"))
        assertFalse(first.sign("M\u0000same words") == second.sign("M\u0000same words"))
        assertTrue(Regex("[0-9a-f]{64}").matches(first.sign("M\u0000same words")))
    }

    @Test
    fun `file store round trips only keyed fixtures and clear removes them`() {
        val (file, store) = store()
        val hmac = signer("test-key-a")
        val rawMessage = "sensitive visible words"
        val rawContact = "Sensitive Contact"
        val saved = state(
            key = "com.whatsapp\u0000whatsapp\u0000${hmac.sign("C\u0000$rawContact")}",
            touchedAtMs = 10_000_000L,
        ).copy(
            lastVisible = listOf(hmac.sign("M\u0000$rawMessage")),
            history = listOf(hmac.sign("M\u0000$rawMessage"), null),
        )

        store.save(listOf(saved))
        val bytes = file.readBytes()

        assertEquals(listOf(saved), store.load())
        assertFalse(bytes.toString(StandardCharsets.UTF_8).contains(rawMessage))
        assertFalse(bytes.toString(StandardCharsets.UTF_8).contains(rawContact))
        store.clear()
        assertEquals(emptyList<CaptureConversationState>(), store.load())
        assertFalse(file.exists())
    }

    @Test
    fun `truncated or corrupt store is rejected at the storage boundary`() {
        val (file, store) = store()
        store.save(listOf(state("one", 10_000_000L)))
        val bytes = file.readBytes()
        file.writeBytes(bytes.copyOf(bytes.size - 3))
        assertThrows(IOException::class.java) { store.load() }

        file.writeBytes(byteArrayOf(1, 2, 3))
        assertThrows(IOException::class.java) { store.load() }
    }

    @Test
    fun `write-time retention expires entries older than seven days`() {
        val now = 1_000_000_000L
        val (file, store) = store(now)
        store.save(listOf(
            state("expired", now - ConversationCaptureRetention.TTL_MS - 1),
            state("boundary", now - ConversationCaptureRetention.TTL_MS),
            state("current", now),
        ))

        assertEquals(listOf("boundary", "current"), store.load().map { it.key })
        assertTrue(file.isFile)
    }

    @Test
    fun `write-time retention keeps 200 history entries per conversation`() {
        val (_, store) = store()
        store.save(listOf(state("one", 10_000_000L, historySize = 240)))

        val restored = store.load().single()
        assertEquals(200, restored.history.size)
        assertEquals("h-one-239", restored.history.last())
    }

    @Test
    fun `write-time retention caps global history at 5000 oldest first`() {
        val (_, store) = store()
        val states = List(26) { index -> state("c-$index", 10_000_000L + index, historySize = 200) }

        store.save(states)

        val restored = store.load()
        assertEquals(5000, restored.sumOf { it.history.size })
        assertEquals("c-25", restored.last().key)
        assertEquals(25, restored.size)
    }

    @Test
    fun `write-time retention keeps only the newest 32 conversations`() {
        val (_, store) = store()
        store.save(List(33) { index -> state("c-$index", 10_000_000L + index, historySize = 0) })

        val restored = store.load()
        assertEquals(32, restored.size)
        assertEquals("c-1", restored.first().key)
        assertEquals("c-32", restored.last().key)
    }

    private fun conversation(contact: String, messages: List<String>) = ConversationCapturePolicy.Conversation(
        contact = contact,
        messages = messages,
        windowId = 7,
    )

    private fun tracker(store: ConversationCaptureStateStore, hmac: CaptureHmac, now: () -> Long) =
        ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign, clock = now)

    @Test
    fun `restart redraw emits zero but appended identical text receives a new sequence`() {
        val (_, store) = store()
        val hmac = signer("test-key-a")
        var now = 10_000_000L
        val firstId = tracker(store, hmac, { now }).newCaptures("whatsapp", conversation("Mum", listOf("same words"))).single().occurrenceId
        val restarted = tracker(store, hmac, { now })

        assertEquals(0, restarted.newCaptures("whatsapp", conversation("Mum", listOf("same words"))).size)
        val appended = restarted.newCaptures("whatsapp", conversation("Mum", listOf("same words", "same words")))
        assertEquals(1, appended.size)
        assertFalse(appended.single().occurrenceId == firstId)
        now += 1000L
    }

    @Test
    fun `same text from another contact or appended next day still alerts`() {
        val (_, store) = store()
        val hmac = signer("test-key-a")
        var now = 10_000_000L
        val first = tracker(store, hmac, { now })
        first.newCaptures("whatsapp", conversation("Mum", listOf("same words")))

        assertEquals(1, first.newCaptures("whatsapp", conversation("Dad", listOf("same words"))).size)
        val restarted = tracker(store, hmac, { now })
        now += 24 * 60 * 60 * 1000L
        assertEquals(1, restarted.newCaptures("whatsapp", conversation("Mum", listOf("same words", "same words"))).size)
    }

    @Test
    fun `corrupt state or replacement key starts empty and alerts`() {
        val (file, store) = store()
        val hmac = signer("test-key-a")
        tracker(store, hmac, { 10_000_000L }).newCaptures("whatsapp", conversation("Mum", listOf("same words")))

        file.writeBytes(byteArrayOf(1, 2, 3))
        assertEquals(1, tracker(store, hmac, { 10_000_000L }).newCaptures("whatsapp", conversation("Mum", listOf("same words"))).size)

        store.clear()
        tracker(store, hmac, { 10_000_000L }).newCaptures("whatsapp", conversation("Mum", listOf("same words")))
        assertEquals(1, tracker(store, signer("test-key-b"), { 10_000_000L }).newCaptures("whatsapp", conversation("Mum", listOf("same words"))).size)
    }

    @Test
    fun `tracker output never persists raw message contact or window identity`() {
        // Mutant: placing raw values in Seen.lastVisible/history or conversationKey leaks them into this actual file.
        val (file, store) = store()
        val rawMessage = "sensitive production-path message"
        val rawContact = "Sensitive Production Contact"
        val rawWindowId = 918273645
        val tracker = tracker(store, signer("test-key-a"), { 10_000_000L })

        tracker.newCaptures("whatsapp", conversation(rawContact, listOf(rawMessage)))
        tracker.newCaptures(
            "whatsapp",
            ConversationCapturePolicy.Conversation(contact = null, messages = listOf(rawMessage), windowId = rawWindowId),
        )
        val persisted = file.readBytes().toString(StandardCharsets.UTF_8)

        assertFalse(persisted.contains(rawMessage))
        assertFalse(persisted.contains(rawContact))
        assertFalse(persisted.contains(rawWindowId.toString()))
    }

    @Test
    fun `clear retain and forget invalidate persisted state`() {
        val (_, store) = store()
        val hmac = signer("test-key-a")
        val tracker = tracker(store, hmac, { 10_000_000L })
        tracker.newCaptures("whatsapp", conversation("Mum", listOf("same words")))

        tracker.clear()
        assertEquals(emptyList<CaptureConversationState>(), store.load())
        tracker.newCaptures("whatsapp", conversation("Mum", listOf("same words")))
        tracker.retainOnly { false }
        assertEquals(emptyList<CaptureConversationState>(), store.load())
        tracker.newCaptures("whatsapp", conversation("Mum", listOf("same words")))
        tracker.forgetApp("whatsapp")
        assertEquals(emptyList<CaptureConversationState>(), store.load())
    }

    @Test
    fun `persistent tracker refuses an unkeyed default signature`() {
        val (_, store) = store()
        assertThrows(IllegalArgumentException::class.java) {
            ConversationCapturePolicy.SeenTracker(store = store)
        }
    }
}
