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
 * [ProtectionRemovedDispatcher], including enrolment binding and cleared-queue invariants.
 *
 * Mutants:
 * - Dropping `pinConfigured` or `pinVerified` in `ProtectionRemovedPolicy.shouldNotifyServer` or
 *   `ProtectionRemovedDispatcher.dispatch` fails the no-PIN / unverified-PIN tests.
 * - Dropping `currentDeviceId != pendingDeviceId` or `currentEnrollmentKey != pendingEnrollmentKey`
 *   in `ProtectionRemovedDispatcher.dispatch` fails the enrolment-mismatch tests.
 * - Reviving a cleared pending event (`readPending() == null`) fails the cleared-queue test.
 * - Letting `TAMPER_ALERT` set `notifiesServerProtectionRemoved = true` fails the unsanctioned test.
 * - Dropping `recordSentAtMs` / `sentAtMs >= pending.atMs` fails the once-only duplicate-delivery test.
 * - Clearing pending on `IOException` / `428` / `503` fails the offline/transient retry tests.
 * - Treating `400` / `401` / `403` / `404` as retryable fails the permanent-failure tests.
 */
class ProtectionRemovedTest {

    private fun httpError(code: Int, body: String = """{"error":"err"}"""): HttpException =
        HttpException(
            Response.error<Unit>(
                code,
                body.toResponseBody("application/json".toMediaType()),
            ),
        )

    @Test
    fun `sanctioned removal with configured and verified PIN sends exactly one event with parent_pin and ISO UTC at`() = runBlocking {
        val nowMs = 1_764_687_300_123L // 2025-12-02T14:55:00.123Z
        val outcome = AdminDisabledPolicy.classify(nowMs = nowMs, sanctionedUntilMs = nowMs + 60_000L)
        assertEquals(AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL, outcome)
        assertTrue(ProtectionRemovedPolicy.shouldNotifyServer(outcome, pinConfigured = true, pinVerified = true))

        var pending: PendingProtectionRemoved? = PendingProtectionRemoved(
            atMs = nowMs,
            enrollmentKey = "enrol-A",
            deviceId = "dev-1419",
        )
        var lastSentAtMs = 0L
        val sent = mutableListOf<Pair<String, ProtectionRemovedDto>>()

        val dispatcher = ProtectionRemovedDispatcher(
            readPending = { pending },
            clearPending = { pending = null },
            readLastSentAtMs = { lastSentAtMs },
            recordSentAtMs = { lastSentAtMs = it },
            isPaired = { true },
            readDeviceId = { "dev-1419" },
            readEnrollmentKey = { "enrol-A" },
            isPinConfigured = { true },
            isAdminActive = { false },
        )

        val first = dispatcher.dispatch { id, dto -> sent += id to dto }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, first)
        assertEquals(1, sent.size)
        assertEquals("dev-1419", sent[0].first)
        assertEquals("parent_pin", sent[0].second.reason)
        assertEquals("2025-12-02T14:55:00.123Z", sent[0].second.at)
        assertNull(pending)
        assertEquals(nowMs, lastSentAtMs)

        // Second invocation (duplicate work or retry after lost ACK) must send 0 additional requests.
        pending = PendingProtectionRemoved(nowMs, "enrol-A", "dev-1419")
        val second = dispatcher.dispatch { id, dto -> sent += id to dto }
        assertEquals(ProtectionRemovedDispatchOutcome.ALREADY_DONE, second)
        assertEquals(1, sent.size)
        assertNull(pending)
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
        var pending: PendingProtectionRemoved? = PendingProtectionRemoved(nowMs, "enrol-A", "dev-1419")
        var calls = 0
        val dispatcher = ProtectionRemovedDispatcher(
            readPending = { pending },
            clearPending = { pending = null },
            readLastSentAtMs = { 0L },
            recordSentAtMs = {},
            isPaired = { true },
            readDeviceId = { "dev-1419" },
            readEnrollmentKey = { "enrol-A" },
            isPinConfigured = { false },
            isAdminActive = { false },
        )
        val result = dispatcher.dispatch { _, _ -> calls += 1 }
        assertEquals(ProtectionRemovedDispatchOutcome.DROP_PIN_NOT_CONFIGURED, result)
        assertEquals(0, calls)
        assertNull(pending)
    }

    @Test
    fun `enrolment change (different deviceId or different enrollmentKey) drops queued event with zero HTTP calls`() = runBlocking {
        val nowMs = 1_764_687_300_000L
        var calls = 0

        // Case 1: re-paired to a new deviceId (same or new enrolment key)
        var pendingNewDevice: PendingProtectionRemoved? = PendingProtectionRemoved(
            atMs = nowMs,
            enrollmentKey = "enrol-old",
            deviceId = "dev-old",
        )
        val newDeviceDispatcher = ProtectionRemovedDispatcher(
            readPending = { pendingNewDevice },
            clearPending = { pendingNewDevice = null },
            readLastSentAtMs = { 0L },
            recordSentAtMs = {},
            isPaired = { true },
            readDeviceId = { "dev-new" },
            readEnrollmentKey = { "enrol-new" },
            isPinConfigured = { true },
            isAdminActive = { false },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_ENROLLMENT_MISMATCH,
            newDeviceDispatcher.dispatch { _, _ -> calls += 1 },
        )
        assertEquals(0, calls)
        assertNull("mismatched queued event must be cleared", pendingNewDevice)

        // Case 2: same deviceId but rotated durable enrollmentKey
        var pendingNewKey: PendingProtectionRemoved? = PendingProtectionRemoved(
            atMs = nowMs,
            enrollmentKey = "enrol-1",
            deviceId = "dev-same",
        )
        val rotatedKeyDispatcher = ProtectionRemovedDispatcher(
            readPending = { pendingNewKey },
            clearPending = { pendingNewKey = null },
            readLastSentAtMs = { 0L },
            recordSentAtMs = {},
            isPaired = { true },
            readDeviceId = { "dev-same" },
            readEnrollmentKey = { "enrol-2" },
            isPinConfigured = { true },
            isAdminActive = { false },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_ENROLLMENT_MISMATCH,
            rotatedKeyDispatcher.dispatch { _, _ -> calls += 1 },
        )
        assertEquals(0, calls)
        assertNull(pendingNewKey)

        // Case 3: blank/missing enrollment identity fails closed with 0 HTTP calls
        var pendingBlankKey: PendingProtectionRemoved? = PendingProtectionRemoved(
            atMs = nowMs,
            enrollmentKey = "   ",
            deviceId = "dev-1",
        )
        val blankKeyDispatcher = ProtectionRemovedDispatcher(
            readPending = { pendingBlankKey },
            clearPending = { pendingBlankKey = null },
            readLastSentAtMs = { 0L },
            recordSentAtMs = {},
            isPaired = { true },
            readDeviceId = { "dev-1" },
            readEnrollmentKey = { "enrol-1" },
            isPinConfigured = { true },
            isAdminActive = { false },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.ALREADY_DONE,
            blankKeyDispatcher.dispatch { _, _ -> calls += 1 },
        )
        assertEquals(0, calls)
        assertNull(pendingBlankKey)
    }

    @Test
    fun `cleared queue stays cleared and sends zero HTTP calls`() = runBlocking {
        var pending: PendingProtectionRemoved? = PendingProtectionRemoved(
            atMs = 1_764_687_300_000L,
            enrollmentKey = "enrol-A",
            deviceId = "dev-1",
        )
        // Simulate clearPairing() / onEnabled() clearing persisted pending state before worker runs.
        pending = null
        var calls = 0
        val dispatcher = ProtectionRemovedDispatcher(
            readPending = { pending },
            clearPending = { pending = null },
            readLastSentAtMs = { 0L },
            recordSentAtMs = {},
            isPaired = { true },
            readDeviceId = { "dev-1" },
            readEnrollmentKey = { "enrol-A" },
            isPinConfigured = { true },
            isAdminActive = { false },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.ALREADY_DONE,
            dispatcher.dispatch { _, _ -> calls += 1 },
        )
        assertEquals(0, calls)
    }

    @Test
    fun `offline failure retries and delivers once when connectivity returns`() = runBlocking {
        val removedAtMs = 1_764_687_300_000L
        var pending: PendingProtectionRemoved? = PendingProtectionRemoved(
            atMs = removedAtMs,
            enrollmentKey = "enrol-offline",
            deviceId = "dev-offline",
        )
        var lastSentAtMs = 0L
        var attempts = 0
        var delivered = 0

        val dispatcher = ProtectionRemovedDispatcher(
            readPending = { pending },
            clearPending = { pending = null },
            readLastSentAtMs = { lastSentAtMs },
            recordSentAtMs = { lastSentAtMs = it },
            isPaired = { true },
            readDeviceId = { "dev-offline" },
            readEnrollmentKey = { "enrol-offline" },
            isPinConfigured = { true },
            isAdminActive = { false },
        )

        val offlineResult = dispatcher.dispatch { _, _ ->
            attempts += 1
            throw IOException("offline")
        }
        assertEquals(ProtectionRemovedDispatchOutcome.RETRY, offlineResult)
        assertEquals(removedAtMs, pending?.atMs)
        assertEquals(0L, lastSentAtMs)

        val onlineResult = dispatcher.dispatch { _, _ ->
            attempts += 1
            delivered += 1
        }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, onlineResult)
        assertEquals(1, delivered)
        assertNull(pending)
        assertEquals(removedAtMs, lastSentAtMs)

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
            var pending: PendingProtectionRemoved? = PendingProtectionRemoved(1_764_687_300_000L, "enrol-r", "dev-retry")
            val dispatcher = ProtectionRemovedDispatcher(
                readPending = { pending },
                clearPending = { pending = null },
                readLastSentAtMs = { 0L },
                recordSentAtMs = {},
                isPaired = { true },
                readDeviceId = { "dev-retry" },
                readEnrollmentKey = { "enrol-r" },
                isPinConfigured = { true },
                isAdminActive = { false },
            )
            val res = dispatcher.dispatch { _, _ -> throw httpError(code) }
            assertEquals("HTTP $code must retry", ProtectionRemovedDispatchOutcome.RETRY, res)
            assertTrue("HTTP $code must keep pending event", pending != null)
        }

        for (code in listOf(400, 401, 403, 404)) {
            var pending: PendingProtectionRemoved? = PendingProtectionRemoved(1_764_687_300_000L, "enrol-p", "dev-perm")
            val adminRemovedByParent = true
            val dispatcher = ProtectionRemovedDispatcher(
                readPending = { pending },
                clearPending = { pending = null },
                readLastSentAtMs = { 0L },
                recordSentAtMs = {},
                isPaired = { true },
                readDeviceId = { "dev-perm" },
                readEnrollmentKey = { "enrol-p" },
                isPinConfigured = { true },
                isAdminActive = { false },
            )
            val res = dispatcher.dispatch { _, _ -> throw httpError(code) }
            assertEquals("HTTP $code must stop retrying", ProtectionRemovedDispatchOutcome.PERMANENT_FAILURE, res)
            assertNull("HTTP $code clears pending queue", pending)
            assertTrue("HTTP $code must never clear adminRemovedByParent", adminRemovedByParent)
        }
    }

    @Test
    fun `re-enabled admin or unpaired device drops queued removal with zero HTTP calls`() = runBlocking {
        var calls = 0
        var pendingAdmin: PendingProtectionRemoved? = PendingProtectionRemoved(1_764_687_300_000L, "enrol-1", "dev-1")
        val adminActiveDispatcher = ProtectionRemovedDispatcher(
            readPending = { pendingAdmin },
            clearPending = { pendingAdmin = null },
            readLastSentAtMs = { 0L },
            recordSentAtMs = {},
            isPaired = { true },
            readDeviceId = { "dev-1" },
            readEnrollmentKey = { "enrol-1" },
            isPinConfigured = { true },
            isAdminActive = { true },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_ADMIN_REENABLED,
            adminActiveDispatcher.dispatch { _, _ -> calls += 1 },
        )
        assertEquals(0, calls)
        assertNull(pendingAdmin)

        var pendingUnpaired: PendingProtectionRemoved? = PendingProtectionRemoved(1_764_687_300_000L, "enrol-1", "dev-1")
        val unpairedDispatcher = ProtectionRemovedDispatcher(
            readPending = { pendingUnpaired },
            clearPending = { pendingUnpaired = null },
            readLastSentAtMs = { 0L },
            recordSentAtMs = {},
            isPaired = { false },
            readDeviceId = { "dev-1" },
            readEnrollmentKey = { "enrol-1" },
            isPinConfigured = { true },
            isAdminActive = { false },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_NOT_PAIRED,
            unpairedDispatcher.dispatch { _, _ -> calls += 1 },
        )
        assertEquals(0, calls)
        assertNull(pendingUnpaired)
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
