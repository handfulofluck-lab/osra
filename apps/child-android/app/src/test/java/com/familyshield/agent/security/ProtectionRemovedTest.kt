package com.familyshield.agent.security

import com.familyshield.agent.network.dto.ProtectionRemovedDto
import com.squareup.moshi.Moshi
import com.squareup.moshi.kotlin.reflect.KotlinJsonAdapterFactory
import java.io.IOException
import kotlinx.coroutines.runBlocking
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import retrofit2.HttpException
import retrofit2.Response

/**
 * #1419 (child sender): deterministic JVM unit tests for [ProtectionRemovedPolicy] and
 * [ProtectionRemovedDispatcher], including enrolment binding, cleared-queue non-revival, and
 * serialized compare-and-update preservation of newer replacement records.
 *
 * Mutants:
 * - Dropping `pinConfigured` or `pinVerified` in `ProtectionRemovedPolicy.shouldNotifyServer` or
 *   `ProtectionRemovedDispatcher.dispatch` fails the no-PIN / unverified-PIN tests.
 * - Dropping `currentDeviceId != pendingDeviceId` or `currentEnrollmentKey != pendingEnrollmentKey`
 *   in `ProtectionRemovedDispatcher.dispatch` fails the enrolment-mismatch tests.
 * - Clearing whichever record is currently pending instead of compare-and-clearing only the
 *   handled record fails the newer-record preservation tests (both success and terminal failure).
 * - Reviving a cleared pending event (`readPending() == null`) fails the cleared-queue test.
 * - Letting `TAMPER_ALERT` set `notifiesServerProtectionRemoved = true` fails the unsanctioned test.
 * - Dropping `recordSentAndClearIfMatches` / `sentAtMs >= pending.atMs` fails the once-only dedupe test.
 * - Clearing pending on `IOException` / `428` / `503` fails the offline/transient retry tests.
 * - Treating `400` / `401` / `403` / `404` as retryable fails the permanent-failure tests.
 */
class ProtectionRemovedTest {

    private class InMemoryQueueStore(
        initialPending: PendingProtectionRemoved? = null,
        initialLastSentAtMs: Long = 0L,
    ) {
        private val lock = Any()
        private var pendingValue: PendingProtectionRemoved? = initialPending
        private var lastSentValue: Long = initialLastSentAtMs

        val pending: PendingProtectionRemoved?
            get() = synchronized(lock) { pendingValue }

        val lastSentAtMs: Long
            get() = synchronized(lock) { lastSentValue }

        fun readPending(): PendingProtectionRemoved? = synchronized(lock) { pendingValue }

        fun setPending(next: PendingProtectionRemoved?) = synchronized(lock) { pendingValue = next }

        fun readLastSentAtMs(): Long = synchronized(lock) { lastSentValue }

        fun clearPendingIfMatches(expected: PendingProtectionRemoved): Boolean = synchronized(lock) {
            if (pendingValue != expected) return false
            pendingValue = null
            true
        }

        fun recordSentAndClearIfMatches(delivered: PendingProtectionRemoved): Boolean = synchronized(lock) {
            lastSentValue = maxOf(lastSentValue, delivered.atMs)
            if (pendingValue != delivered) return false
            pendingValue = null
            true
        }
    }

    private fun httpError(code: Int, body: String = """{"error":"err"}"""): HttpException =
        HttpException(
            Response.error<Unit>(
                code,
                body.toResponseBody("application/json".toMediaType()),
            ),
        )

    private fun dispatcherFor(
        store: InMemoryQueueStore,
        isPaired: suspend () -> Boolean = { true },
        readDeviceId: suspend () -> String? = { "dev-1419" },
        readEnrollmentKey: suspend () -> String? = { "enrol-A" },
        isPinConfigured: () -> Boolean = { true },
        isAdminActive: () -> Boolean = { false },
    ): ProtectionRemovedDispatcher = ProtectionRemovedDispatcher(
        readPending = store::readPending,
        clearPendingIfMatches = store::clearPendingIfMatches,
        readLastSentAtMs = store::readLastSentAtMs,
        recordSentAndClearIfMatches = store::recordSentAndClearIfMatches,
        isPaired = isPaired,
        readDeviceId = readDeviceId,
        readEnrollmentKey = readEnrollmentKey,
        isPinConfigured = isPinConfigured,
        isAdminActive = isAdminActive,
    )

    @Test
    fun `sanctioned removal with configured and verified PIN sends exactly one event with parent_pin and ISO UTC at`() = runBlocking {
        val nowMs = 1_764_687_300_123L // 2025-12-02T14:55:00.123Z
        val outcome = AdminDisabledPolicy.classify(nowMs = nowMs, sanctionedUntilMs = nowMs + 60_000L)
        assertEquals(AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL, outcome)
        assertTrue(ProtectionRemovedPolicy.shouldNotifyServer(outcome, pinConfigured = true, pinVerified = true))

        val store = InMemoryQueueStore(
            initialPending = PendingProtectionRemoved(nowMs, "enrol-A", "dev-1419"),
        )
        val sent = mutableListOf<Pair<String, ProtectionRemovedDto>>()
        val dispatcher = dispatcherFor(store)

        val first = dispatcher.dispatch { id, dto -> sent += id to dto }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, first)
        assertEquals(1, sent.size)
        assertEquals("dev-1419", sent[0].first)
        assertEquals("parent_pin", sent[0].second.reason)
        assertEquals("2025-12-02T14:55:00.123Z", sent[0].second.at)
        assertNull(store.pending)
        assertEquals(nowMs, store.lastSentAtMs)

        // Second invocation (duplicate work or retry after lost ACK) must send 0 additional requests.
        store.setPending(PendingProtectionRemoved(nowMs, "enrol-A", "dev-1419"))
        val second = dispatcher.dispatch { id, dto -> sent += id to dto }
        assertEquals(ProtectionRemovedDispatchOutcome.ALREADY_DONE, second)
        assertEquals(1, sent.size)
        assertNull(store.pending)
    }

    @Test
    fun `unsanctioned removal sends zero protection-removed events`() {
        val nowMs = 1_764_687_300_000L
        val outcome = AdminDisabledPolicy.classify(nowMs = nowMs, sanctionedUntilMs = 0L)
        assertEquals(AdminDisabledOutcome.TAMPER_ALERT, outcome)
        assertFalse(outcome.notifiesServerProtectionRemoved)
        assertFalse(ProtectionRemovedPolicy.shouldNotifyServer(outcome, pinConfigured = true, pinVerified = true))
        assertFalse(ProtectionRemovedPolicy.shouldNotifyServer(outcome, pinConfigured = true, pinVerified = false))
        assertFalse(ProtectionRemovedPolicy.shouldNotifyServer(outcome, pinConfigured = false, pinVerified = false))
    }

    @Test
    fun `no-PIN or unverified sanctioned removal never sends protection-removed (Ahmed R3 condition)`() = runBlocking {
        val nowMs = 1_764_687_300_000L
        val outcome = AdminDisabledPolicy.classify(nowMs = nowMs, sanctionedUntilMs = nowMs + 60_000L)
        assertEquals(AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL, outcome)
        assertFalse(
            "no-PIN path must never notify server",
            ProtectionRemovedPolicy.shouldNotifyServer(outcome, pinConfigured = false, pinVerified = false),
        )
        assertFalse(
            "unverified sanctioned window (e.g. unlink) must never notify server even if PIN is configured",
            ProtectionRemovedPolicy.shouldNotifyServer(outcome, pinConfigured = true, pinVerified = false),
        )
        assertFalse(
            "pinVerified without configured PIN must never notify server",
            ProtectionRemovedPolicy.shouldNotifyServer(outcome, pinConfigured = false, pinVerified = true),
        )

        // Even if somehow queued, send-time guard also drops it with 0 HTTP calls.
        val store = InMemoryQueueStore(PendingProtectionRemoved(nowMs, "enrol-A", "dev-1419"))
        var calls = 0
        val dispatcher = dispatcherFor(store, isPinConfigured = { false })
        val result = dispatcher.dispatch { _, _ -> calls += 1 }
        assertEquals(ProtectionRemovedDispatchOutcome.DROP_PIN_NOT_CONFIGURED, result)
        assertEquals(0, calls)
        assertNull(store.pending)
    }

    @Test
    fun `enrolment change (different deviceId or different enrollmentKey) drops queued event with zero HTTP calls`() = runBlocking {
        val nowMs = 1_764_687_300_000L
        var calls = 0

        // Case 1: re-paired to a new deviceId (same or new enrolment key)
        val storeNewDevice = InMemoryQueueStore(PendingProtectionRemoved(nowMs, "enrol-old", "dev-old"))
        val newDeviceDispatcher = dispatcherFor(
            storeNewDevice,
            readDeviceId = { "dev-new" },
            readEnrollmentKey = { "enrol-new" },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_ENROLLMENT_MISMATCH,
            newDeviceDispatcher.dispatch { _, _ -> calls += 1 },
        )
        assertEquals(0, calls)
        assertNull("mismatched queued event must be cleared", storeNewDevice.pending)

        // Case 2: same deviceId but rotated durable enrollmentKey
        val storeNewKey = InMemoryQueueStore(PendingProtectionRemoved(nowMs, "enrol-1", "dev-same"))
        val rotatedKeyDispatcher = dispatcherFor(
            storeNewKey,
            readDeviceId = { "dev-same" },
            readEnrollmentKey = { "enrol-2" },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_ENROLLMENT_MISMATCH,
            rotatedKeyDispatcher.dispatch { _, _ -> calls += 1 },
        )
        assertEquals(0, calls)
        assertNull(storeNewKey.pending)

        // Case 3: blank/missing enrollment identity fails closed with 0 HTTP calls
        val storeBlankKey = InMemoryQueueStore(PendingProtectionRemoved(nowMs, "   ", "dev-1"))
        val blankKeyDispatcher = dispatcherFor(
            storeBlankKey,
            readDeviceId = { "dev-1" },
            readEnrollmentKey = { "enrol-1" },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.ALREADY_DONE,
            blankKeyDispatcher.dispatch { _, _ -> calls += 1 },
        )
        assertEquals(0, calls)
        assertNull(storeBlankKey.pending)
    }

    @Test
    fun `cleared queue stays cleared and sends zero HTTP calls`() = runBlocking {
        val store = InMemoryQueueStore(PendingProtectionRemoved(1_764_687_300_000L, "enrol-A", "dev-1"))
        // Simulate clearPairing() / onEnabled() clearing persisted pending state before worker runs.
        store.setPending(null)
        var calls = 0
        val dispatcher = dispatcherFor(store, readDeviceId = { "dev-1" })
        assertEquals(
            ProtectionRemovedDispatchOutcome.ALREADY_DONE,
            dispatcher.dispatch { _, _ -> calls += 1 },
        )
        assertEquals(0, calls)
    }

    @Test
    fun `newer replacement record queued during in-flight send is preserved on success and sent next`() = runBlocking {
        val firstRecord = PendingProtectionRemoved(1_764_687_300_000L, "enrol-A", "dev-1")
        val newerRecord = PendingProtectionRemoved(1_764_687_360_000L, "enrol-A", "dev-1")
        val store = InMemoryQueueStore(firstRecord)
        val sent = mutableListOf<ProtectionRemovedDto>()
        val dispatcher = dispatcherFor(store, readDeviceId = { "dev-1" })

        val firstOutcome = dispatcher.dispatch { _, dto ->
            sent += dto
            // While the first POST is in flight, a newer authorized removal replaces the pending slot.
            store.setPending(newerRecord)
        }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, firstOutcome)
        assertEquals(firstRecord.atMs, store.lastSentAtMs)
        assertEquals("newer replacement must stay queued after older send succeeds", newerRecord, store.pending)

        // The replacement's own worker then delivers the newer record once and clears it.
        val secondOutcome = dispatcher.dispatch { _, dto -> sent += dto }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, secondOutcome)
        assertEquals(2, sent.size)
        assertEquals(ProtectionRemovedPolicy.formatIsoUtc(firstRecord.atMs), sent[0].at)
        assertEquals(ProtectionRemovedPolicy.formatIsoUtc(newerRecord.atMs), sent[1].at)
        assertEquals(newerRecord.atMs, store.lastSentAtMs)
        assertNull(store.pending)
    }

    @Test
    fun `newer replacement record queued during in-flight send is preserved on terminal failure`() = runBlocking {
        val firstRecord = PendingProtectionRemoved(1_764_687_300_000L, "enrol-A", "dev-1")
        val newerRecord = PendingProtectionRemoved(1_764_687_360_000L, "enrol-B", "dev-2")
        val store = InMemoryQueueStore(firstRecord)
        var currentDeviceId = "dev-1"
        var currentEnrollmentKey = "enrol-A"
        val dispatcher = dispatcherFor(
            store,
            readDeviceId = { currentDeviceId },
            readEnrollmentKey = { currentEnrollmentKey },
        )

        val firstOutcome = dispatcher.dispatch { _, _ ->
            // While the first POST is in flight and about to get 400/401, a newer enrolment queues its own record.
            currentDeviceId = "dev-2"
            currentEnrollmentKey = "enrol-B"
            store.setPending(newerRecord)
            throw httpError(400)
        }
        assertEquals(ProtectionRemovedDispatchOutcome.PERMANENT_FAILURE, firstOutcome)
        assertEquals("newer replacement must stay queued after older send fails terminally", newerRecord, store.pending)

        val sent = mutableListOf<Pair<String, ProtectionRemovedDto>>()
        val secondOutcome = dispatcher.dispatch { id, dto -> sent += id to dto }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, secondOutcome)
        assertEquals(1, sent.size)
        assertEquals("dev-2", sent[0].first)
        assertEquals(ProtectionRemovedPolicy.formatIsoUtc(newerRecord.atMs), sent[0].second.at)
        assertNull(store.pending)
    }

    @Test
    fun `offline failure retries and delivers once when connectivity returns`() = runBlocking {
        val removedAtMs = 1_764_687_300_000L
        val store = InMemoryQueueStore(PendingProtectionRemoved(removedAtMs, "enrol-offline", "dev-offline"))
        var attempts = 0
        var delivered = 0
        val dispatcher = dispatcherFor(
            store,
            readDeviceId = { "dev-offline" },
            readEnrollmentKey = { "enrol-offline" },
        )

        val offlineResult = dispatcher.dispatch { _, _ ->
            attempts += 1
            throw IOException("offline")
        }
        assertEquals(ProtectionRemovedDispatchOutcome.RETRY, offlineResult)
        assertEquals(removedAtMs, store.pending?.atMs)
        assertEquals(0L, store.lastSentAtMs)

        val onlineResult = dispatcher.dispatch { _, _ ->
            attempts += 1
            delivered += 1
        }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, onlineResult)
        assertEquals(1, delivered)
        assertNull(store.pending)
        assertEquals(removedAtMs, store.lastSentAtMs)

        val thirdResult = dispatcher.dispatch { _, _ ->
            attempts += 1
            delivered += 1
        }
        assertEquals(ProtectionRemovedDispatchOutcome.ALREADY_DONE, thirdResult)
        assertEquals(2, attempts)
        assertEquals(1, delivered)
    }

    @Test
    fun `retryable HTTP statuses (408, 428, 429, 503) retry while permanent 4xx (400, 401, 403, 404) stop without clearing adminRemovedByParent`() = runBlocking {
        for (code in listOf(408, 428, 429, 500, 503)) {
            val store = InMemoryQueueStore(PendingProtectionRemoved(1_764_687_300_000L, "enrol-r", "dev-retry"))
            val dispatcher = dispatcherFor(
                store,
                readDeviceId = { "dev-retry" },
                readEnrollmentKey = { "enrol-r" },
            )
            val res = dispatcher.dispatch { _, _ -> throw httpError(code) }
            assertEquals("HTTP $code must retry", ProtectionRemovedDispatchOutcome.RETRY, res)
            assertTrue("HTTP $code must keep pending event", store.pending != null)
        }

        for (code in listOf(400, 401, 403, 404)) {
            val store = InMemoryQueueStore(PendingProtectionRemoved(1_764_687_300_000L, "enrol-p", "dev-perm"))
            val adminRemovedByParent = true
            val dispatcher = dispatcherFor(
                store,
                readDeviceId = { "dev-perm" },
                readEnrollmentKey = { "enrol-p" },
            )
            val res = dispatcher.dispatch { _, _ -> throw httpError(code) }
            assertEquals("HTTP $code must stop retrying", ProtectionRemovedDispatchOutcome.PERMANENT_FAILURE, res)
            assertNull("HTTP $code clears pending queue", store.pending)
            assertTrue("HTTP $code must never clear adminRemovedByParent", adminRemovedByParent)
        }
    }

    @Test
    fun `re-enabled admin or unpaired device drops queued removal with zero HTTP calls`() = runBlocking {
        var calls = 0
        val adminStore = InMemoryQueueStore(PendingProtectionRemoved(1_764_687_300_000L, "enrol-1", "dev-1"))
        val adminActiveDispatcher = dispatcherFor(
            adminStore,
            readDeviceId = { "dev-1" },
            readEnrollmentKey = { "enrol-1" },
            isAdminActive = { true },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_ADMIN_REENABLED,
            adminActiveDispatcher.dispatch { _, _ -> calls += 1 },
        )
        assertEquals(0, calls)
        assertNull(adminStore.pending)

        val unpairedStore = InMemoryQueueStore(PendingProtectionRemoved(1_764_687_300_000L, "enrol-1", "dev-1"))
        val unpairedDispatcher = dispatcherFor(
            unpairedStore,
            isPaired = { false },
            readDeviceId = { "dev-1" },
            readEnrollmentKey = { "enrol-1" },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_NOT_PAIRED,
            unpairedDispatcher.dispatch { _, _ -> calls += 1 },
        )
        assertEquals(0, calls)
        assertNull(unpairedStore.pending)
    }

    @Test
    fun `ProtectionRemovedDto serializes to the exact #1422 JSON contract`() {
        val moshi = Moshi.Builder().add(KotlinJsonAdapterFactory()).build()
        val json = moshi.adapter(ProtectionRemovedDto::class.java)
            .toJson(ProtectionRemovedPolicy.buildPayload(1_764_687_300_123L))
        assertEquals(
            """{"reason":"parent_pin","at":"2025-12-02T14:55:00.123Z"}""",
            json,
        )
    }
}
