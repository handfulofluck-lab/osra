package com.familyshield.agent.social

import java.io.File
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PersistentCaptureAdmissionTest {
    private fun signer(key: String) = CaptureHmac { value ->
        val mac = javax.crypto.Mac.getInstance("HmacSHA256")
        mac.init(javax.crypto.spec.SecretKeySpec(key.toByteArray(), "HmacSHA256"))
        mac.doFinal(value.toByteArray(StandardCharsets.UTF_8)).joinToString("") { "%02x".format(it) }
    }

    private fun store(): ConversationCaptureFileStore {
        val directory = Files.createTempDirectory("capture-admission").toFile()
        return ConversationCaptureFileStore(File(directory, "state.bin"), clock = { 10_000_000L })
    }

    private fun conversation(text: String) = ConversationCapturePolicy.Conversation(
        contact = "Peer",
        messages = listOf(text),
        windowId = 7,
    )

    private fun state(key: String) = CaptureConversationState(
        key = key,
        signatures = linkedSetOf("sig-$key"),
        nextOccurrenceId = 2L,
        touchedAtMs = 10_000_000L,
        lastVisible = listOf("visible-$key"),
        history = listOf("history-$key"),
        tailItemCount = null,
    )

    @Test
    fun `refused admission does not commit and only the next natural scrape retries`() = runBlocking {
        // Mutant: committing before admission suppresses the retry and store.load() already contains the occurrence.
        val store = store()
        val hmac = signer("admission-key")
        val tracker = ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign)
        var admissions = 0

        val refused = tracker.newCapturesDurable("whatsapp", conversation("repeat")) {
            admissions += 1
            false
        }
        assertTrue(refused.isEmpty())
        assertEquals(1, admissions)
        assertEquals(emptyList<CaptureConversationState>(), store.load())

        val admitted = tracker.newCapturesDurable("whatsapp", conversation("repeat")) {
            admissions += 1
            true
        }
        assertEquals(1, admitted.size)
        assertEquals(2, admissions)
        val restarted = ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign)
        assertEquals(0, restarted.newCaptures("whatsapp", conversation("repeat")).size)
    }

    @Test
    fun `a process reading after admission but before commitment re-admits`() = runBlocking {
        // Mutant: writing state before invoking durable admission makes this nested fresh tracker emit zero.
        val store = store()
        val hmac = signer("death-key")
        val tracker = ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign)
        var admittedByNextProcess = -1
        val admittedQueueRows = mutableListOf<ConversationCapturePolicy.Capture>()

        tracker.newCapturesDurable("whatsapp", conversation("repeat")) { capture ->
            admittedQueueRows += capture
            val nextProcess = ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign)
            admittedByNextProcess = nextProcess.newCaptures("whatsapp", conversation("repeat")).size
            true
        }

        assertEquals(1, admittedQueueRows.size)
        assertEquals(1, admittedByNextProcess)
    }

    @Test
    fun `concurrent occurrences commit in admission order across all 14 app keys`() = runBlocking {
        // Mutant: a missing or incorrect per-app Mutex drops or reorders one app's two occurrences.
        for (appKey in MonitoredApps.APP_KEYS) {
            val store = store()
            val hmac = signer("concurrency-key")
            val tracker = ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign)
            val firstEntered = CompletableDeferred<Unit>()
            val releaseFirst = CompletableDeferred<Unit>()
            var firstId = ""
            var secondId = ""

            val first = launch {
                firstId = tracker.newCapturesDurable(appKey, conversation("first")) {
                    firstEntered.complete(Unit)
                    releaseFirst.await()
                    true
                }.single().occurrenceId
            }
            firstEntered.await()
            val second = launch {
                secondId = tracker.newCapturesDurable(appKey, conversation("second")) { true }.single().occurrenceId
            }
            yield()
            releaseFirst.complete(Unit)
            first.join()
            second.join()

            assertTrue("$appKey first occurrence", firstId.endsWith("\u00001"))
            assertTrue("$appKey second occurrence", secondId.endsWith("\u00002"))
            assertEquals(
                "$appKey ordered history",
                listOf(hmac.sign("M\u0000first"), hmac.sign("M\u0000second")),
                store.load().single().history.filterNotNull(),
            )
        }
    }

    @Test
    fun `pause during an active batch stops the remaining admissions`() = runBlocking {
        // Mutant: checking generation only at batch start and commit lets the second admission run after clear.
        val store = store()
        val hmac = signer("batch-pause-key")
        val tracker = ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign)
        val version = tracker.captureVersion()
        val firstEntered = CompletableDeferred<Unit>()
        val releaseFirst = CompletableDeferred<Unit>()
        val conversation = ConversationCapturePolicy.Conversation(
            contact = "Peer",
            messages = listOf("first", "second"),
            windowId = 7,
        )
        var admissions = 0

        val job = launch {
            tracker.newCapturesDurable("whatsapp", conversation, expectedVersion = version) {
                admissions += 1
                firstEntered.complete(Unit)
                releaseFirst.await()
                true
            }
        }
        firstEntered.await()
        tracker.clear()
        releaseFirst.complete(Unit)
        job.join()

        assertEquals(1, admissions)
        assertEquals(emptyList<CaptureConversationState>(), store.load())
    }

    @Test
    fun `a new last line equal to the old last line is admitted after restart`() {
        // Mutant: restored trailing-suffix and neighbour heuristics suppress the repeated new last line.
        val store = store()
        val hmac = signer("restart-last-line-key")
        val first = ConversationCapturePolicy.Conversation(contact = "Mum", messages = listOf("old last"), windowId = 7)
        ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign).newCaptures("whatsapp", first)

        val nextProcess = ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign)
        val later = ConversationCapturePolicy.Conversation(contact = "Mum", messages = listOf("different", "old last"), windowId = 7)
        assertEquals(listOf("different", "old last"), nextProcess.newCaptures("whatsapp", later).map { it.text })
    }

    @Test
    fun `anonymous window state is not restored into a new process visit`() {
        // Mutant: restoring the anonymous window/generation key makes the fresh-process visit emit zero.
        val store = store()
        val hmac = signer("anonymous-restart-key")
        val anonymous = ConversationCapturePolicy.Conversation(contact = null, messages = listOf("same"), windowId = 42)
        ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign).newCaptures(
            "whatsapp",
            anonymous,
            windowGeneration = 1,
        )

        val nextProcess = ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign)
        assertEquals(1, nextProcess.newCaptures("whatsapp", anonymous, windowGeneration = 1).size)
    }

    @Test
    fun `an app tombstone hides stale state until a valid full save`() {
        // Mutant: removing tombstone filtering restores the opted-out app's old occurrence after recreation.
        val store = store()
        val whatsapp = state("com.whatsapp\u0000whatsapp\u0000conversation")
        val instagram = state("com.instagram.android\u0000instagram\u0000conversation")
        store.save(listOf(whatsapp, instagram))

        store.invalidate("whatsapp")
        assertEquals(listOf(instagram.key), store.load().map { it.key })

        val replacement = whatsapp.copy(history = listOf("new-history"), touchedAtMs = 10_000_001L)
        store.save(listOf(replacement))
        assertEquals(listOf(replacement), store.load())
    }

    @Test
    fun `failed global tombstone falls back to blanking state before recreation`() {
        // Mutant: ignoring clear failure lets the next process restore the pre-pause occurrence.
        val initial = state("com.whatsapp\u0000whatsapp\u0000conversation")
        val store = FakeStore(listOf(initial), failInvalidation = true)
        val hmac = signer("clear-key")
        ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign).clear()
        assertEquals(emptyList<CaptureConversationState>(), store.states)

        val restarted = ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign)
        assertEquals(1, restarted.newCaptures("whatsapp", conversation("repeat")).size)
    }

    @Test
    fun `failed global tombstone and blanking stay untrusted and log only scope all`() {
        // Mutant: omitting allUntrusted suppresses the second identical scrape after global clear.
        val initial = state("com.whatsapp\u0000whatsapp\u0000conversation")
        val store = FakeStore(listOf(initial), failInvalidation = true, failSave = true)
        val health = mutableListOf<String>()
        val hmac = signer("global-untrusted-key")
        val tracker = ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign, health = health::add)

        tracker.clear()
        assertEquals(1, tracker.newCaptures("whatsapp", conversation("sensitive global message")).size)
        assertEquals(1, tracker.newCaptures("whatsapp", conversation("sensitive global message")).size)
        assertTrue(health.any { it.contains("scope=all") })
        assertFalse(health.any { it.contains("sensitive global message") })
    }

    @Test
    fun `failed tombstone and blanking stay untrusted and log only the app scope`() {
        // Mutant: committing after both failures suppresses the second identical scrape instead of failing open.
        val initial = state("com.whatsapp\u0000whatsapp\u0000conversation")
        val store = FakeStore(listOf(initial), failInvalidation = true, failSave = true)
        val health = mutableListOf<String>()
        val hmac = signer("untrusted-key")
        val tracker = ConversationCapturePolicy.SeenTracker(store = store, signature = hmac::sign, health = health::add)

        tracker.forgetApp("whatsapp")
        assertEquals(1, tracker.newCaptures("whatsapp", conversation("sensitive message")).size)
        assertEquals(1, tracker.newCaptures("whatsapp", conversation("sensitive message")).size)
        assertTrue(health.any { it.contains("whatsapp") })
        assertFalse(health.any { it.contains("sensitive message") })
    }

    private class FakeStore(
        var states: List<CaptureConversationState>,
        private val failInvalidation: Boolean,
        private val failSave: Boolean = false,
    ) : ConversationCaptureStateStore {
        override fun load(): List<CaptureConversationState> = states

        override fun save(states: List<CaptureConversationState>) {
            if (failSave) throw java.io.IOException("synthetic save failure")
            this.states = states
        }

        override fun clear() {
            if (failInvalidation) throw java.io.IOException("synthetic tombstone failure")
            states = emptyList()
        }

        override fun invalidate(appKey: String) {
            if (failInvalidation) throw java.io.IOException("synthetic tombstone failure")
            states = states.filterNot { it.key.split('\u0000').getOrNull(1) == appKey }
        }
    }
}
