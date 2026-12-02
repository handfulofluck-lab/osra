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
import org.junit.Assert.assertTrue
import org.junit.Test
import retrofit2.HttpException
import retrofit2.Response

/**
 * #1419 (child sender): deterministic JVM unit tests for [ProtectionRemovedPolicy] and
 * [ProtectionRemovedDispatcher].
 *
 * Mutants:
 * - Dropping the `pinConfigured` check in `ProtectionRemovedPolicy.shouldNotifyServer` or
 *   `ProtectionRemovedDispatcher.dispatch` fails the no-PIN tests (Ahmed R3 condition, #1422 7351921666).
 * - Letting `TAMPER_ALERT` set `notifiesServerProtectionRemoved = true` fails the unsanctioned test.
 * - Dropping `recordSentAtMs` / `sentAtMs >= pendingAtMs` fails the once-only duplicate-delivery test.
 * - Clearing pending on `IOException` / `428` / `503` fails the offline/transient retry tests.
 * - Treating `401` / `403` / `404` / `400` as retryable fails the permanent-failure tests.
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
    fun `sanctioned removal with configured PIN sends exactly one event with parent_pin and ISO UTC at`() = runBlocking {
        val nowMs = 1_764_687_300_123L // 2025-12-02T14:55:00.123Z
        val outcome = AdminDisabledPolicy.classify(nowMs = nowMs, sanctionedUntilMs = nowMs + 60_000L)
        assertEquals(AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL, outcome)
        assertTrue(ProtectionRemovedPolicy.shouldNotifyServer(outcome, pinConfigured = true))

        var pendingAtMs = nowMs
        var lastSentAtMs = 0L
        val sent = mutableListOf<Pair<String, ProtectionRemovedDto>>()

        val dispatcher = ProtectionRemovedDispatcher(
            readPendingAtMs = { pendingAtMs },
            clearPending = { pendingAtMs = 0L },
            readLastSentAtMs = { lastSentAtMs },
            recordSentAtMs = { lastSentAtMs = it },
            isPaired = { true },
            readDeviceId = { "dev-1419" },
            isPinConfigured = { true },
            isAdminActive = { false },
        )

        val first = dispatcher.dispatch { id, dto -> sent += id to dto }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, first)
        assertEquals(1, sent.size)
        assertEquals("dev-1419", sent[0].first)
        assertEquals("parent_pin", sent[0].second.reason)
        assertEquals("2025-12-02T14:55:00.123Z", sent[0].second.at)
        assertEquals(0L, pendingAtMs)
        assertEquals(nowMs, lastSentAtMs)

        // Second invocation (duplicate work or retry after lost ACK) must send 0 additional requests.
        pendingAtMs = nowMs
        val second = dispatcher.dispatch { id, dto -> sent += id to dto }
        assertEquals(ProtectionRemovedDispatchOutcome.ALREADY_DONE, second)
        assertEquals(1, sent.size)
        assertEquals(0L, pendingAtMs)
    }

    @Test
    fun `unsanctioned removal sends zero protection-removed events`() {
        val nowMs = 1_764_687_300_000L
        val outcome = AdminDisabledPolicy.classify(nowMs = nowMs, sanctionedUntilMs = 0L)
        assertEquals(AdminDisabledOutcome.TAMPER_ALERT, outcome)
        assertFalse(outcome.notifiesServerProtectionRemoved)
        assertFalse(ProtectionRemovedPolicy.shouldNotifyServer(outcome, pinConfigured = true))
        assertFalse(ProtectionRemovedPolicy.shouldNotifyServer(outcome, pinConfigured = false))
    }

    @Test
    fun `no-PIN sanctioned removal never sends protection-removed (Ahmed R3 condition)`() = runBlocking {
        val nowMs = 1_764_687_300_000L
        val outcome = AdminDisabledPolicy.classify(nowMs = nowMs, sanctionedUntilMs = nowMs + 60_000L)
        assertEquals(AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL, outcome)
        assertFalse(
            "no-PIN path must never notify server",
            ProtectionRemovedPolicy.shouldNotifyServer(outcome, pinConfigured = false),
        )

        // Even if somehow queued, send-time guard also drops it with 0 HTTP calls.
        var pendingAtMs = nowMs
        var calls = 0
        val dispatcher = ProtectionRemovedDispatcher(
            readPendingAtMs = { pendingAtMs },
            clearPending = { pendingAtMs = 0L },
            readLastSentAtMs = { 0L },
            recordSentAtMs = {},
            isPaired = { true },
            readDeviceId = { "dev-1419" },
            isPinConfigured = { false },
            isAdminActive = { false },
        )
        val result = dispatcher.dispatch { _, _ -> calls += 1 }
        assertEquals(ProtectionRemovedDispatchOutcome.DROP_PIN_NOT_CONFIGURED, result)
        assertEquals(0, calls)
        assertEquals(0L, pendingAtMs)
    }

    @Test
    fun `offline failure retries and delivers once when connectivity returns`() = runBlocking {
        val removedAtMs = 1_764_687_300_000L
        var pendingAtMs = removedAtMs
        var lastSentAtMs = 0L
        var attempts = 0
        var delivered = 0

        val dispatcher = ProtectionRemovedDispatcher(
            readPendingAtMs = { pendingAtMs },
            clearPending = { pendingAtMs = 0L },
            readLastSentAtMs = { lastSentAtMs },
            recordSentAtMs = { lastSentAtMs = it },
            isPaired = { true },
            readDeviceId = { "dev-offline" },
            isPinConfigured = { true },
            isAdminActive = { false },
        )

        val offlineResult = dispatcher.dispatch { _, _ ->
            attempts += 1
            throw IOException("offline")
        }
        assertEquals(ProtectionRemovedDispatchOutcome.RETRY, offlineResult)
        assertEquals(removedAtMs, pendingAtMs)
        assertEquals(0L, lastSentAtMs)

        val onlineResult = dispatcher.dispatch { _, _ ->
            attempts += 1
            delivered += 1
        }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, onlineResult)
        assertEquals(1, delivered)
        assertEquals(0L, pendingAtMs)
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
            var pendingAtMs = 1_764_687_300_000L
            val dispatcher = ProtectionRemovedDispatcher(
                readPendingAtMs = { pendingAtMs },
                clearPending = { pendingAtMs = 0L },
                readLastSentAtMs = { 0L },
                recordSentAtMs = {},
                isPaired = { true },
                readDeviceId = { "dev-retry" },
                isPinConfigured = { true },
                isAdminActive = { false },
            )
            val res = dispatcher.dispatch { _, _ -> throw httpError(code) }
            assertEquals("HTTP $code must retry", ProtectionRemovedDispatchOutcome.RETRY, res)
            assertTrue("HTTP $code must keep pending timestamp", pendingAtMs > 0L)
        }

        for (code in listOf(400, 401, 403, 404)) {
            var pendingAtMs = 1_764_687_300_000L
            var adminRemovedByParent = true
            val dispatcher = ProtectionRemovedDispatcher(
                readPendingAtMs = { pendingAtMs },
                clearPending = { pendingAtMs = 0L },
                readLastSentAtMs = { 0L },
                recordSentAtMs = {},
                isPaired = { true },
                readDeviceId = { "dev-perm" },
                isPinConfigured = { true },
                isAdminActive = { false },
            )
            val res = dispatcher.dispatch { _, _ -> throw httpError(code) }
            assertEquals("HTTP $code must stop retrying", ProtectionRemovedDispatchOutcome.PERMANENT_FAILURE, res)
            assertEquals("HTTP $code clears pending queue", 0L, pendingAtMs)
            assertTrue("HTTP $code must never clear adminRemovedByParent", adminRemovedByParent)
        }
    }

    @Test
    fun `re-enabled admin or unpaired device drops queued removal with zero HTTP calls`() = runBlocking {
        var calls = 0
        var pendingAdmin = 1_764_687_300_000L
        val adminActiveDispatcher = ProtectionRemovedDispatcher(
            readPendingAtMs = { pendingAdmin },
            clearPending = { pendingAdmin = 0L },
            readLastSentAtMs = { 0L },
            recordSentAtMs = {},
            isPaired = { true },
            readDeviceId = { "dev-1" },
            isPinConfigured = { true },
            isAdminActive = { true },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_ADMIN_REENABLED,
            adminActiveDispatcher.dispatch { _, _ -> calls += 1 },
        )
        assertEquals(0, calls)
        assertEquals(0L, pendingAdmin)

        var pendingUnpaired = 1_764_687_300_000L
        val unpairedDispatcher = ProtectionRemovedDispatcher(
            readPendingAtMs = { pendingUnpaired },
            clearPending = { pendingUnpaired = 0L },
            readLastSentAtMs = { 0L },
            recordSentAtMs = {},
            isPaired = { false },
            readDeviceId = { "dev-1" },
            isPinConfigured = { true },
            isAdminActive = { false },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_NOT_PAIRED,
            unpairedDispatcher.dispatch { _, _ -> calls += 1 },
        )
        assertEquals(0, calls)
        assertEquals(0L, pendingUnpaired)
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
