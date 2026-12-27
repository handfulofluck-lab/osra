package com.familyshield.agent.security

import android.content.SharedPreferences
import com.familyshield.agent.network.dto.ProtectionRemovedDto
import com.familyshield.agent.services.AccessibilityGuardPinGate
import com.familyshield.agent.setup.PairingLifecycleState
import com.squareup.moshi.Moshi
import com.squareup.moshi.kotlin.reflect.KotlinJsonAdapterFactory
import java.io.File
import java.io.IOException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.runBlocking
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import retrofit2.HttpException
import retrofit2.Response

/**
 * Comprehensive behavioral suite for removal notices:
 * - A1-A5: five delivery scenarios (event-based holds, explicit unknown admin read, confirmed re-enable)
 * - B1-B2 + D2 + same-millisecond distinct events: 128-bit local eventId & enrolment-scoped receipts
 * - Controls 1-3: existing passing delivery controls preserved
 * - C1-C4: four additional mutant-killing coverage checks
 * - Held-in-flight, replacement-in-flight, D3.1 (103/97 split, separate rejection tracking, late failure
 *   never undoes ack), D3.2 (no time/pass-count send or expiry), supersession vs ambiguous suspension,
 *   and real SharedPreferences persistence/restart/upgrade/repair-sentinel tests.
 */
class ProtectionRemovedEventsTest {

    private class FakePrefs(
        val backing: MutableMap<String, Any?> = mutableMapOf(),
        val failCommits: AtomicBoolean = AtomicBoolean(false),
    ) : SharedPreferences {
        override fun getAll(): MutableMap<String, *> = HashMap(backing)
        override fun getString(key: String?, defValue: String?): String? = (backing[key] as? String) ?: defValue
        override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? = defValues
        override fun getInt(key: String?, defValue: Int): Int = (backing[key] as? Int) ?: defValue
        override fun getLong(key: String?, defValue: Long): Long = (backing[key] as? Long) ?: defValue
        override fun getFloat(key: String?, defValue: Float): Float = (backing[key] as? Float) ?: defValue
        override fun getBoolean(key: String?, defValue: Boolean): Boolean = (backing[key] as? Boolean) ?: defValue
        override fun contains(key: String?): Boolean = backing.containsKey(key)
        override fun registerOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun unregisterOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            private val pending = mutableMapOf<String, Any?>()
            private var cleared = false
            override fun putString(key: String?, value: String?) = apply { if (key != null) pending[key] = value }
            override fun putStringSet(key: String?, values: MutableSet<String>?) = this
            override fun putInt(key: String?, value: Int) = apply { if (key != null) pending[key] = value }
            override fun putLong(key: String?, value: Long) = apply { if (key != null) pending[key] = value }
            override fun putFloat(key: String?, value: Float) = apply { if (key != null) pending[key] = value }
            override fun putBoolean(key: String?, value: Boolean) = apply { if (key != null) pending[key] = value }
            override fun remove(key: String?) = apply { if (key != null) pending[key] = null }
            override fun clear() = apply { cleared = true }
            override fun commit(): Boolean {
                if (failCommits.get()) return false
                if (cleared) backing.clear()
                pending.forEach { (k, v) -> if (v == null) backing.remove(k) else backing[k] = v }
                return true
            }
            override fun apply() { commit() }
        }
    }

    /**
     * Second fake mode mirroring Android's `SharedPreferencesImpl.commitToMemory()` behavior:
     * - `commit()` mutates [memoryMap] BEFORE attempting the durable disk flush.
     * - Mirrors AOSP's `changesMade` short-circuit: if every key already equals its value in
     *   [memoryMap], `commit()` returns `true` immediately without touching [diskMap]!
     * - When [failDiskWrites] is true and changes were made, [memoryMap] keeps the written values
     *   while [diskMap] stays unchanged and `commit()` returns `false`.
     * - [recreateFromDisk] constructs a fresh in-memory instance initialized solely from [diskMap],
     *   modeling process death and restart.
     */
    private class MemoryBeforeDiskFakePrefs(
        val diskMap: MutableMap<String, Any?>,
        val failDiskWrites: AtomicBoolean = AtomicBoolean(false),
        /** False: an `apply()` has not reached the disk yet. */
        val applyReachesDisk: Boolean = true,
    ) : SharedPreferences {
        val memoryMap: MutableMap<String, Any?> = HashMap(diskMap)

        fun recreateFromDisk(): MemoryBeforeDiskFakePrefs =
            MemoryBeforeDiskFakePrefs(diskMap = diskMap, failDiskWrites = failDiskWrites)

        override fun getAll(): MutableMap<String, *> = HashMap(memoryMap)
        override fun getString(key: String?, defValue: String?): String? = (memoryMap[key] as? String) ?: defValue
        override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? = defValues
        override fun getInt(key: String?, defValue: Int): Int = (memoryMap[key] as? Int) ?: defValue
        override fun getLong(key: String?, defValue: Long): Long = (memoryMap[key] as? Long) ?: defValue
        override fun getFloat(key: String?, defValue: Float): Float = (memoryMap[key] as? Float) ?: defValue
        override fun getBoolean(key: String?, defValue: Boolean): Boolean = (memoryMap[key] as? Boolean) ?: defValue
        override fun contains(key: String?): Boolean = memoryMap.containsKey(key)
        override fun registerOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun unregisterOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            private val staged = mutableMapOf<String, Any?>()
            private var cleared = false
            override fun putString(key: String?, value: String?) = apply { if (key != null) staged[key] = value }
            override fun putStringSet(key: String?, values: MutableSet<String>?) = this
            override fun putInt(key: String?, value: Int) = apply { if (key != null) staged[key] = value }
            override fun putLong(key: String?, value: Long) = apply { if (key != null) staged[key] = value }
            override fun putFloat(key: String?, value: Float) = apply { if (key != null) staged[key] = value }
            override fun putBoolean(key: String?, value: Boolean) = apply { if (key != null) staged[key] = value }
            override fun remove(key: String?) = apply { if (key != null) staged[key] = null }
            override fun clear() = apply { cleared = true }
            override fun commit(): Boolean {
                var changesMade = false
                if (cleared && memoryMap.isNotEmpty()) {
                    memoryMap.clear()
                    changesMade = true
                }
                for ((k, v) in staged) {
                    if (v == null) {
                        if (memoryMap.containsKey(k)) {
                            memoryMap.remove(k)
                            changesMade = true
                        }
                    } else if (!memoryMap.containsKey(k) || memoryMap[k] != v) {
                        memoryMap[k] = v
                        changesMade = true
                    }
                }
                if (!changesMade) return true
                if (failDiskWrites.get()) return false
                diskMap.clear()
                diskMap.putAll(memoryMap)
                return true
            }
            override fun apply() {
                if (applyReachesDisk) {
                    commit()
                } else {
                    staged.forEach { (k, v) -> if (v == null) memoryMap.remove(k) else memoryMap[k] = v }
                }
            }
        }
    }

    private fun buildSecureStore(prefs: FakePrefs): SecureStore = SecureStore {
        SecureStoreOpener<SharedPreferences>(
            openEncrypted = { prefs },
            openPlain = { FakePrefs() },
            empty = { NoopSharedPreferences() },
            deleteFile = {},
            entries = { s -> s.all.filterValues { it is String }.mapValues { it.value as String } },
            contains = { s, k -> s.contains(k) },
            putAll = { s, vals -> s.edit().apply { vals.forEach { (k, v) -> putString(k, v) } }.commit() },
            log = { _, _ -> },
            preservePrimaryOnFailure = { true },
        )
    }

    private fun httpError(code: Int, body: String = """{"error":"err"}"""): HttpException =
        HttpException(
            Response.error<Unit>(
                code,
                body.toResponseBody("application/json".toMediaType()),
            ),
        )

    private fun dispatcherFor(
        store: InMemoryProtectionRemovedStore,
        isPaired: suspend () -> Boolean = { true },
        readDeviceId: suspend () -> String? = { "dev-A" },
        readEnrollmentKey: suspend () -> String? = { "enrol-A" },
        isAdminActive: () -> Boolean = { false },
        fromOnDisabled: Boolean = false,
        readPinStatus: () -> ParentPinStatus = { ParentPinStatus.SET },
        readPairingState: suspend () -> PairingLifecycleState = { PairingLifecycleState.PAIRED },
    ): ProtectionRemovedDispatcher = ProtectionRemovedDispatcher(
        readPending = store::readPending,
        clearPendingIfMatches = store::clearPendingIfMatches,
        isEventDelivered = store::isEventDelivered,
        isEventRejected = store::isEventRejected,
        recordSentAndClearIfMatches = { store.recordSentAndClearIfMatches(it) },
        recordRejectedAndClearIfMatches = { store.recordRejectedAndClearIfMatches(it) },
        markObservedInactiveIfMatches = store::markObservedInactiveIfMatches,
        isPaired = isPaired,
        readDeviceId = readDeviceId,
        readEnrollmentKey = readEnrollmentKey,
        isAdminActive = isAdminActive,
        fromOnDisabled = fromOnDisabled,
        readPinStatus = readPinStatus,
        readPairingState = readPairingState,
        confirmPreSend = { expected ->
            store.confirmPreSendEligibility(
                expected = expected,
                freshPairingState = readPairingState(),
                freshDeviceId = readDeviceId(),
                freshEnrollmentKey = readEnrollmentKey(),
            )
        },
    )

    private fun locateAppDir(): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            if (File(dir, "src/main/java").isDirectory) return dir
            if (File(dir, "app/src/main/java").isDirectory) return File(dir, "app")
            if (File(dir, "apps/child-android/app/src/main/java").isDirectory) {
                return File(dir, "apps/child-android/app")
            }
            dir = dir.parentFile
        }
        error("Could not locate apps/child-android/app")
    }

    // ------------------------------------------------------------------------
    // A1-A5: Five delivery scenarios (carried over from fail-first commit)
    // ------------------------------------------------------------------------

    @Test
    fun `A1 - PIN UNVERIFIABLE with active admin holds record, then later SET and inactive pass delivers once`() = runBlocking {
        val record = PendingProtectionRemoved(atMs = 1_766_000_000_000L, enrollmentKey = "enrol-A", deviceId = "dev-A")
        val store = InMemoryProtectionRemovedStore(record)
        val pinStatus = AtomicReference(ParentPinStatus.UNVERIFIABLE)
        val adminActive = AtomicBoolean(true)
        val delivered = AtomicInteger(0)

        fun workerPass() = dispatcherFor(
            store = store,
            isAdminActive = { adminActive.get() },
            readPinStatus = { pinStatus.get() },
        )

        val first = workerPass().dispatch { _, _ -> delivered.incrementAndGet() }
        assertEquals(ProtectionRemovedDispatchOutcome.HOLD_ADMIN_ACTIVE_UNCONFIRMED, first)
        assertTrue(first.keepsPendingOpen)
        assertNotNull("A1: pending record must stay intact on ambiguous active reading", store.pending)
        assertEquals(0, delivered.get())

        pinStatus.set(ParentPinStatus.SET)
        adminActive.set(false)
        val second = workerPass().dispatch { _, _ -> delivered.incrementAndGet() }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, second)
        assertEquals(1, delivered.get())
        assertNull(store.pending)
        assertTrue(store.isEventDelivered("enrol-A", record.eventId))
    }

    @Test
    fun `A2 - PIN SET with failed direct send then active worker pass holds, then delivers once online`() = runBlocking {
        val record = PendingProtectionRemoved(atMs = 1_766_000_010_000L, enrollmentKey = "enrol-A", deviceId = "dev-A")
        val store = InMemoryProtectionRemovedStore(record)
        val adminActive = AtomicBoolean(true)
        val attempts = AtomicInteger(0)
        val delivered = AtomicInteger(0)

        fun pass(fromOnDisabled: Boolean) = dispatcherFor(
            store = store,
            isAdminActive = { !fromOnDisabled && adminActive.get() },
            fromOnDisabled = fromOnDisabled,
        )

        // Direct pass while network down -> RETRY
        val pass1 = pass(fromOnDisabled = true).dispatch { _, _ ->
            attempts.incrementAndGet()
            throw IOException("offline")
        }
        assertEquals(ProtectionRemovedDispatchOutcome.RETRY, pass1)
        assertNotNull(store.pending)
        assertFalse("direct pass must not stamp observedInactive", store.pending!!.observedInactive)

        // Worker pass sees active admin before removal completes -> hold, keep pending
        val pass2 = pass(fromOnDisabled = false).dispatch { _, _ ->
            attempts.incrementAndGet()
            delivered.incrementAndGet()
        }
        assertEquals(ProtectionRemovedDispatchOutcome.HOLD_ADMIN_ACTIVE_UNCONFIRMED, pass2)
        assertNotNull("A2: record must survive transient active reading", store.pending)

        // Network returns and admin is inactive -> SENT once
        adminActive.set(false)
        val pass3 = pass(fromOnDisabled = false).dispatch { _, _ ->
            attempts.incrementAndGet()
            delivered.incrementAndGet()
        }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, pass3)
        assertEquals(1, delivered.get())
        assertEquals(2, attempts.get())
        assertNull(store.pending)
    }

    @Test
    fun `A3 - PIN SET with worker pass before direct pass holds, then direct pass sends once`() = runBlocking {
        val record = PendingProtectionRemoved(atMs = 1_766_000_020_000L, enrollmentKey = "enrol-A", deviceId = "dev-A")
        val store = InMemoryProtectionRemovedStore(record)
        val delivered = AtomicInteger(0)

        fun pass(fromOnDisabled: Boolean) = dispatcherFor(
            store = store,
            isAdminActive = { !fromOnDisabled },
            fromOnDisabled = fromOnDisabled,
        )

        val workerFirst = pass(fromOnDisabled = false).dispatch { _, _ -> delivered.incrementAndGet() }
        assertEquals(ProtectionRemovedDispatchOutcome.HOLD_ADMIN_ACTIVE_UNCONFIRMED, workerFirst)
        assertNotNull(store.pending)
        assertEquals(0, delivered.get())

        val directSecond = pass(fromOnDisabled = true).dispatch { _, _ -> delivered.incrementAndGet() }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, directSecond)
        assertEquals(1, delivered.get())
        assertNull(store.pending)

        val furtherPass = pass(fromOnDisabled = false).dispatch { _, _ -> delivered.incrementAndGet() }
        assertEquals(ProtectionRemovedDispatchOutcome.ALREADY_DONE, furtherPass)
        assertEquals(1, delivered.get())
    }

    @Test
    fun `A4 - all worker passes reading active with no enable signal hold without erasing, then direct pass sends once`() = runBlocking {
        val record = PendingProtectionRemoved(atMs = 1_766_000_030_000L, enrollmentKey = "enrol-A", deviceId = "dev-A")
        val store = InMemoryProtectionRemovedStore(record)
        val delivered = AtomicInteger(0)

        fun pass(fromOnDisabled: Boolean) = dispatcherFor(
            store = store,
            isAdminActive = { !fromOnDisabled },
            fromOnDisabled = fromOnDisabled,
        )

        repeat(5) { passIdx ->
            val outcome = pass(fromOnDisabled = false).dispatch { _, _ -> delivered.incrementAndGet() }
            assertEquals("A4 pass $passIdx must hold", ProtectionRemovedDispatchOutcome.HOLD_ADMIN_ACTIVE_UNCONFIRMED, outcome)
            assertNotNull("A4 pass $passIdx must preserve pending record", store.pending)
            assertEquals("A4 pass $passIdx must send 0 HTTP", 0, delivered.get())
        }

        val direct = pass(fromOnDisabled = true).dispatch { _, _ -> delivered.incrementAndGet() }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, direct)
        assertEquals(1, delivered.get())
        assertNull(store.pending)
    }

    @Test
    fun `A5 - throwing admin reader returns explicit unknown hold outcome without throwing or erasing`() = runBlocking {
        val record = PendingProtectionRemoved(atMs = 1_766_000_040_000L, enrollmentKey = "enrol-A", deviceId = "dev-A")
        val store = InMemoryProtectionRemovedStore(record)
        val delivered = AtomicInteger(0)

        val throwingDispatcher = dispatcherFor(
            store = store,
            isAdminActive = { throw IllegalStateException("DPM binder unavailable") },
            fromOnDisabled = false,
        )

        val outcome = throwingDispatcher.dispatch { _, _ -> delivered.incrementAndGet() }
        assertEquals(ProtectionRemovedDispatchOutcome.HOLD_ADMIN_UNKNOWN, outcome)
        assertTrue(outcome.keepsPendingOpen)
        assertNotNull("A5: pending record must be preserved", store.pending)
        assertFalse("A5: unknown read must never stamp observedInactive", store.pending!!.observedInactive)
        assertEquals(0, delivered.get())

        // Later pass when admin reader recovers as inactive -> delivers once.
        val recoveredOutcome = dispatcherFor(store = store, isAdminActive = { false }).dispatch { _, _ ->
            delivered.incrementAndGet()
        }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, recoveredOutcome)
        assertEquals(1, delivered.get())
        assertNull(store.pending)
    }

    // ------------------------------------------------------------------------
    // B1, B2, and D2: Clock ordering and enrolment-change scenarios
    // ------------------------------------------------------------------------

    @Test
    fun `B1 - later authorized removal stamped earlier after clock moves back delivers once`() = runBlocking {
        val t = 1_766_000_100_000L
        val event1 = PendingProtectionRemoved(atMs = t, enrollmentKey = "enrol-A", deviceId = "dev-A")
        val store = InMemoryProtectionRemovedStore(event1)
        val sent = mutableListOf<ProtectionRemovedDto>()

        assertEquals(ProtectionRemovedDispatchOutcome.SENT, dispatcherFor(store).dispatch { _, dto -> sent += dto })
        assertEquals(1, sent.size)

        // Clock moves back by 5 seconds before a distinct later authorized removal.
        val event2 = PendingProtectionRemoved(atMs = t - 5_000L, enrollmentKey = "enrol-A", deviceId = "dev-A")
        store.setPending(event2)
        val secondOutcome = dispatcherFor(store).dispatch { _, dto -> sent += dto }
        assertEquals("B1: earlier wall-clock removal must still deliver once", ProtectionRemovedDispatchOutcome.SENT, secondOutcome)
        assertEquals(2, sent.size)
        assertTrue(store.isEventDelivered("enrol-A", event1.eventId))
        assertTrue(store.isEventDelivered("enrol-A", event2.eventId))
        assertNull(store.pending)
    }

    @Test
    fun `B2 - enrolment B removal at equal wall time after enrolment A delivery without repair reset delivers once`() = runBlocking {
        val t = 1_766_000_200_000L
        val currentDev = AtomicReference("dev-A")
        val currentEnrol = AtomicReference("enrol-A")
        val eventA = PendingProtectionRemoved(atMs = t, enrollmentKey = "enrol-A", deviceId = "dev-A")
        val store = InMemoryProtectionRemovedStore(
            initialPending = eventA,
            readCurrentEnrollmentKey = { currentEnrol.get() },
        )
        val delivered = AtomicInteger(0)

        fun pass() = dispatcherFor(
            store = store,
            readDeviceId = { currentDev.get() },
            readEnrollmentKey = { currentEnrol.get() },
        )

        assertEquals(ProtectionRemovedDispatchOutcome.SENT, pass().dispatch { _, _ -> delivered.incrementAndGet() })
        assertEquals(1, delivered.get())

        // Switch to enrolment B without clearing receipt state; B removal at same wall time T (even
        // if eventId were reused across enrolments) must deliver once under enrolment B.
        currentDev.set("dev-B")
        currentEnrol.set("enrol-B")
        store.setPending(PendingProtectionRemoved(atMs = t, enrollmentKey = "enrol-B", deviceId = "dev-B", eventId = eventA.eventId))
        val secondOutcome = pass().dispatch { _, _ -> delivered.incrementAndGet() }
        assertEquals("B2: receipt of A must never settle B", ProtectionRemovedDispatchOutcome.SENT, secondOutcome)
        assertEquals(2, delivered.get())
        assertNull(store.pending)
    }

    @Test
    fun `D2 - in-flight enrolment-change race (A on wire, B saved, A acked, then B removal at equal time)`() = runBlocking {
        val t = 1_766_000_300_000L
        val currentDev = AtomicReference("dev-A")
        val currentEnrol = AtomicReference("enrol-A")
        val eventA = PendingProtectionRemoved(atMs = t, enrollmentKey = "enrol-A", deviceId = "dev-A")
        val store = InMemoryProtectionRemovedStore(
            initialPending = eventA,
            readCurrentEnrollmentKey = { currentEnrol.get() },
        )
        val sentDevices = mutableListOf<String>()

        fun pass() = dispatcherFor(
            store = store,
            readDeviceId = { currentDev.get() },
            readEnrollmentKey = { currentEnrol.get() },
        )

        // A's POST is on the wire when device re-pairs to B and clears repair state; A then receives 200 OK.
        val firstOutcome = pass().dispatch { devId, _ ->
            sentDevices += devId
            currentDev.set("dev-B")
            currentEnrol.set("enrol-B")
            store.clearForRepair()
        }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, firstOutcome)
        assertFalse("late ack of A must write nothing under enrolment B", store.isEventDelivered("enrol-B", eventA.eventId))
        assertFalse("late ack of A must write nothing under enrolment A after switch", store.isEventDelivered("enrol-A", eventA.eventId))

        // Later B removal at the exact same wall time T must still deliver once.
        val eventB = PendingProtectionRemoved(atMs = t, enrollmentKey = "enrol-B", deviceId = "dev-B")
        store.setPending(eventB)
        val secondOutcome = pass().dispatch { devId, _ -> sentDevices += devId }
        assertEquals("D2: late ack of A must not block B removal at equal time", ProtectionRemovedDispatchOutcome.SENT, secondOutcome)
        assertEquals(listOf("dev-A", "dev-B"), sentDevices)
        assertTrue(store.isEventDelivered("enrol-B", eventB.eventId))
        assertNull(store.pending)
    }

    // ------------------------------------------------------------------------
    // Three existing passing delivery controls (preserved)
    // ------------------------------------------------------------------------

    @Test
    fun `Control 1 - confirmed re-enable with onEnabled clears pending and sends nothing`() = runBlocking {
        val store = InMemoryProtectionRemovedStore(PendingProtectionRemoved(1_766_000_400_000L, "enrol-A", "dev-A"))
        val attempts = AtomicInteger(0)
        store.clearPending()
        val dispatcher = dispatcherFor(store = store, isAdminActive = { true })
        assertEquals(ProtectionRemovedDispatchOutcome.ALREADY_DONE, dispatcher.dispatch { _, _ -> attempts.incrementAndGet() })
        assertEquals(0, attempts.get())
    }

    @Test
    fun `Control 2 - confirmed re-enable with missed onEnabled after removal seen complete clears without send`() = runBlocking {
        val store = InMemoryProtectionRemovedStore(PendingProtectionRemoved(1_766_000_410_000L, "enrol-A", "dev-A"))
        val adminActive = AtomicBoolean(false)
        val delivered = AtomicInteger(0)
        val dispatcher = dispatcherFor(store = store, isAdminActive = { adminActive.get() })

        // First pass sees admin inactive (removal complete -> observedInactive persisted), send fails transiently -> RETRY.
        assertEquals(
            ProtectionRemovedDispatchOutcome.RETRY,
            dispatcher.dispatch { _, _ -> throw IOException("offline") },
        )
        assertTrue("first inactive pass must persist observedInactive", store.pending!!.observedInactive)

        // Admin is re-enabled later with onEnabled missed -> confirmed re-enable clears without send.
        adminActive.set(true)
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_ADMIN_REENABLED,
            dispatcher.dispatch { _, _ -> delivered.incrementAndGet() },
        )
        assertEquals(0, delivered.get())
        assertNull(store.pending)
    }

    @Test
    fun `Control 3 - no window failed direct send delivers exactly once on later pass`() = runBlocking {
        val store = InMemoryProtectionRemovedStore(PendingProtectionRemoved(1_766_000_420_000L, "enrol-A", "dev-A"))
        val delivered = AtomicInteger(0)
        assertEquals(
            ProtectionRemovedDispatchOutcome.RETRY,
            dispatcherFor(store, fromOnDisabled = true).dispatch { _, _ -> throw IOException("offline") },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.SENT,
            dispatcherFor(store, isAdminActive = { false }).dispatch { _, _ -> delivered.incrementAndGet() },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.ALREADY_DONE,
            dispatcherFor(store, isAdminActive = { false }).dispatch { _, _ -> delivered.incrementAndGet() },
        )
        assertEquals(1, delivered.get())
        assertNull(store.pending)
    }

    // ------------------------------------------------------------------------
    // C1-C4: Four additional coverage checks
    // ------------------------------------------------------------------------

    @Test
    fun `C1 - AccessibilityGuardPinGate isGuardCoverActive respects grace window before and at grace end`() {
        val prefs = FakePrefs()
        val marker = InMemoryParentPinMarkerStore()
        val pinStore = ParentPinStore(buildSecureStore(prefs), marker) { false }
        assertTrue(pinStore.set("4829", deviceId = "dev-c1"))

        val graceUntil = 50_000L
        assertFalse(
            "C1: before grace end, guard cover must stand down",
            AccessibilityGuardPinGate.isGuardCoverActive(
                pinStore = pinStore,
                deviceId = "dev-c1",
                setupCompleted = true,
                graceUntilMs = graceUntil,
                nowMs = graceUntil - 1L,
            ),
        )
        assertTrue(
            "C1: at exact grace end, guard cover must return",
            AccessibilityGuardPinGate.isGuardCoverActive(
                pinStore = pinStore,
                deviceId = "dev-c1",
                setupCompleted = true,
                graceUntilMs = graceUntil,
                nowMs = graceUntil,
            ),
        )
    }

    @Test
    fun `C2 - GuardianAdminOnDisabledCoordinator refuses blank or whitespace deviceId or enrollmentKey even when PIN is SET`() {
        val blankValues = listOf(null, "", "   ")
        for (status in listOf(ParentPinStatus.SET, ParentPinStatus.UNVERIFIABLE)) {
            for (badKey in blankValues) {
                val action = GuardianAdminOnDisabledCoordinator.handleSanctionedRemoval(
                    outcome = AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL,
                    removedAtMs = 1_766_000_500_000L,
                    consumePinVerified = { true },
                    readDeviceId = { "dev-c2" },
                    readEnrollmentKey = { badKey },
                    resolvePinStatus = { status },
                    enqueue = { error("C2: must never enqueue with blank enrollmentKey=$badKey status=$status") },
                    sendNow = { error("C2: must never send with blank enrollmentKey=$badKey status=$status") },
                )
                assertEquals(ProtectionRemovedPolicy.OnDisabledAction.DO_NOTHING, action)
            }
            for (badDev in blankValues) {
                val action = GuardianAdminOnDisabledCoordinator.handleSanctionedRemoval(
                    outcome = AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL,
                    removedAtMs = 1_766_000_500_000L,
                    consumePinVerified = { true },
                    readDeviceId = { badDev },
                    readEnrollmentKey = { "enrol-c2" },
                    resolvePinStatus = { status },
                    enqueue = { error("C2: must never enqueue with blank deviceId=$badDev status=$status") },
                    sendNow = { error("C2: must never send with blank deviceId=$badDev status=$status") },
                )
                assertEquals(ProtectionRemovedPolicy.OnDisabledAction.DO_NOTHING, action)
            }
        }
    }

    @Test
    fun `C3 - ProtectionRemovedDispatcher reads ParentPinStatus exactly once on the SENT path`() = runBlocking {
        val store = InMemoryProtectionRemovedStore(PendingProtectionRemoved(1_766_000_600_000L, "enrol-c3", "dev-c3"))
        val pinStatusReads = AtomicInteger(0)
        val delivered = AtomicInteger(0)
        val dispatcher = dispatcherFor(
            store = store,
            readDeviceId = { "dev-c3" },
            readEnrollmentKey = { "enrol-c3" },
            readPinStatus = {
                if (pinStatusReads.incrementAndGet() == 1) ParentPinStatus.SET else ParentPinStatus.CONFIRMED_ABSENT
            },
        )

        assertEquals(ProtectionRemovedDispatchOutcome.SENT, dispatcher.dispatch { _, _ -> delivered.incrementAndGet() })
        assertEquals("C3: PIN status must be read exactly once on SENT path", 1, pinStatusReads.get())
        assertEquals(1, delivered.get())
    }

    @Test
    fun `C4 - ParentPinStore failed repair cooldown recovers immediately when elapsed clock jumps backwards`() {
        val prefs = FakePrefs(mutableMapOf(SecureStore.KEY_PARENT_PIN to ParentPin.hash("4829")))
        val marker = InMemoryParentPinMarkerStore(initialPresent = false, failCommits = true)
        val clockMs = AtomicLong(100_000L)
        val pinStore = ParentPinStore(
            secureStore = buildSecureStore(prefs),
            markerStore = marker,
            hasSetupCompleted = { false },
            elapsedMsClock = { clockMs.get() },
        )

        assertEquals(ParentPinStatus.SET, pinStore.resolveStatus("dev-c4", setupCompletedOnce = true))
        assertEquals(1, marker.commitCalls)

        // Elapsed clock jumps backwards to 5_000 ms: repair must retry immediately (within one cooldown of the jump).
        clockMs.set(5_000L)
        assertEquals(ParentPinStatus.SET, pinStore.resolveStatus("dev-c4", setupCompletedOnce = true))
        assertEquals("C4: backwards clock jump must retry failed repair immediately", 2, marker.commitCalls)

        // Cooldown now anchors at 5_000 ms: blocked at +59_999 ms, retried again at +60_000 ms.
        clockMs.set(5_000L + ParentPinStore.FAILED_MARKER_REPAIR_COOLDOWN_MS - 1L)
        assertEquals(ParentPinStatus.SET, pinStore.resolveStatus("dev-c4", setupCompletedOnce = true))
        assertEquals(2, marker.commitCalls)

        clockMs.set(5_000L + ParentPinStore.FAILED_MARKER_REPAIR_COOLDOWN_MS)
        assertEquals(ParentPinStatus.SET, pinStore.resolveStatus("dev-c4", setupCompletedOnce = true))
        assertEquals(3, marker.commitCalls)
    }

    // ------------------------------------------------------------------------
    // Contract checks carried over from fail-first commit
    // ------------------------------------------------------------------------

    @Test
    fun `D1 D2 D3 - TamperState persists 128-bit eventId, enrolment-scoped delivered and rejected sets, and observedInactive or suspended flags`() {
        val tamperSrc = File(locateAppDir(), "src/main/java/com/familyshield/agent/security/TamperState.kt").readText()
        assertTrue("TamperState must persist protection_removed_pending_event_id", tamperSrc.contains("protection_removed_pending_event_id"))
        assertTrue("TamperState must persist protection_removed_pending_observed_inactive", tamperSrc.contains("protection_removed_pending_observed_inactive"))
        assertTrue("TamperState must persist protection_removed_pending_suspended", tamperSrc.contains("protection_removed_pending_suspended"))
        assertTrue("TamperState must persist enrolment-scoped delivered event IDs", tamperSrc.contains("protection_removed_delivered_event_ids"))
        assertTrue("TamperState must persist separate enrolment-scoped rejected event IDs (D3.1)", tamperSrc.contains("protection_removed_rejected_event_ids"))

        // D1 privacy rule: eventId must NEVER be logged at Log.i level in production files.
        val prodFiles = listOf(
            "src/main/java/com/familyshield/agent/security/ProtectionRemoved.kt",
            "src/main/java/com/familyshield/agent/security/ProtectionRemovedWorker.kt",
            "src/main/java/com/familyshield/agent/security/GuardianAdminReceiver.kt",
            "src/main/java/com/familyshield/agent/security/TamperState.kt",
        )
        for (rel in prodFiles) {
            val src = File(locateAppDir(), rel).readText()
            val infoLines = src.lines().filter { it.contains("Log.i(") }
            for (line in infoLines) {
                assertFalse("D1: $rel must never log eventId at Log.i: $line", line.contains("eventId"))
            }
        }
    }

    @Test
    fun `Supersession and suspension - GuardianAdminReceiver TAMPER_ALERT handles provably older vs ambiguous pending notice without touching tamper alert`() {
        val receiverSrc = File(locateAppDir(), "src/main/java/com/familyshield/agent/security/GuardianAdminReceiver.kt").readText()
        val tamperBranch = receiverSrc
            .substringAfter("AdminDisabledOutcome.TAMPER_ALERT ->", missingDelimiterValue = "")
            .substringBefore("private fun sendNowBeforeUninstall(", missingDelimiterValue = "")
        assertTrue(
            "TAMPER_ALERT branch must invoke TamperState.handleUnauthorizedAdminDisabled",
            tamperBranch.contains("TamperState.handleUnauthorizedAdminDisabled("),
        )
        assertFalse(
            "TAMPER_ALERT branch must never reference ProtectionRemovedWorker",
            tamperBranch.contains("ProtectionRemovedWorker"),
        )
        assertTrue("TAMPER_ALERT branch keeps tamper enqueue intact", tamperBranch.contains("TamperAlertWorker.enqueue("))
        assertTrue("TAMPER_ALERT branch keeps direct tamper post intact", tamperBranch.contains("TamperAlertWorker.postAdminRemovedNow("))
    }

    // ------------------------------------------------------------------------
    // Extended behavioral tests: D1 same-ms, held-in-flight, replacement-in-flight,
    // D3.1, D3.2, supersession/suspension, and SharedPrefs persistence
    // ------------------------------------------------------------------------

    @Test
    fun `D1 - same-millisecond two removals of one enrolment get distinct 128-bit random eventIds and both deliver once`() = runBlocking {
        val t = 1_766_000_700_000L
        val ids = (1..20).map { ProtectionRemovedEventId.generate() }
        assertEquals("all generated 128-bit eventIds must be distinct", 20, ids.toSet().size)
        val hexRegex = Regex("^[0-9a-f]{32}$")
        for (id in ids) {
            assertTrue("eventId must be 32 lowercase hex chars (128 bits): $id", hexRegex.matches(id))
        }

        val queued = mutableListOf<PendingProtectionRemoved>()
        repeat(2) {
            GuardianAdminOnDisabledCoordinator.handleSanctionedRemoval(
                outcome = AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL,
                removedAtMs = t,
                consumePinVerified = { true },
                readDeviceId = { "dev-A" },
                readEnrollmentKey = { "enrol-A" },
                resolvePinStatus = { ParentPinStatus.SET },
                enqueue = { queued += it },
                sendNow = {},
            )
        }
        assertEquals(2, queued.size)
        assertNotEquals("same-millisecond removals must have distinct eventIds", queued[0].eventId, queued[1].eventId)

        val store = InMemoryProtectionRemovedStore(queued[0])
        val payloads = mutableListOf<String>()
        val moshi = Moshi.Builder().add(KotlinJsonAdapterFactory()).build()
        val adapter = moshi.adapter(ProtectionRemovedDto::class.java)

        assertEquals(ProtectionRemovedDispatchOutcome.SENT, dispatcherFor(store).dispatch { _, dto -> payloads += adapter.toJson(dto) })
        store.setPending(queued[1])
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, dispatcherFor(store).dispatch { _, dto -> payloads += adapter.toJson(dto) })
        assertEquals(2, payloads.size)
        // Wire payload stays exact #1422 shape with zero eventId leakage.
        for (json in payloads) {
            assertFalse("wire payload must not include eventId", json.contains("eventId"))
            assertFalse("wire payload must not include event id value", json.contains(queued[0].eventId) || json.contains(queued[1].eventId))
        }
    }

    @Test
    fun `Held in flight - ambiguous second disable suspends E1 while direct POST is on the wire (ACK clears E1, failure keeps E1 suspended)`() = runBlocking {
        // Subcase A: direct POST for E1 is in flight -> ambiguous unauthorized disable suspends E1 -> ACK arrives.
        val e1 = PendingProtectionRemoved(1_766_000_800_000L, "enrol-A", "dev-A")
        val storeAck = InMemoryProtectionRemovedStore(e1)
        val ackOutcome = dispatcherFor(storeAck, fromOnDisabled = true).dispatch { _, _ ->
            // Ambiguous second unauthorized disable suspends E1 while POST is in flight.
            assertEquals(
                UnauthorizedDisablePendingAction.SUSPENDED,
                storeAck.handleUnauthorizedAdminDisabled("enrol-A"),
            )
            assertTrue(storeAck.pending!!.suspended)
        }
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, ackOutcome)
        assertTrue("ACK must record E1 delivered even though suspended in flight", storeAck.isEventDelivered("enrol-A", e1.eventId))
        assertNull("ACK must clear suspended E1 by event identity (ignoring hold flags)", storeAck.pending)

        // Subcase B: direct POST for E1 is in flight -> ambiguous unauthorized disable suspends E1 -> I/O failure.
        val e1Fail = PendingProtectionRemoved(1_766_000_810_000L, "enrol-A", "dev-A")
        val storeFail = InMemoryProtectionRemovedStore(e1Fail)
        val failOutcome = dispatcherFor(storeFail, fromOnDisabled = true).dispatch { _, _ ->
            assertEquals(
                UnauthorizedDisablePendingAction.SUSPENDED,
                storeFail.handleUnauthorizedAdminDisabled("enrol-A"),
            )
            throw IOException("network dropped")
        }
        assertEquals(ProtectionRemovedDispatchOutcome.RETRY, failOutcome)
        assertFalse(storeFail.isEventDelivered("enrol-A", e1Fail.eventId))
        assertNotNull(storeFail.pending)
        assertTrue("failed in-flight send must preserve suspended state", storeFail.pending!!.suspended)

        // Neither direct pass nor worker pass delivers suspended E1.
        val sends = AtomicInteger(0)
        assertEquals(
            ProtectionRemovedDispatchOutcome.HOLD_SUSPENDED,
            dispatcherFor(storeFail, fromOnDisabled = true).dispatch { _, _ -> sends.incrementAndGet() },
        )
        assertEquals(
            ProtectionRemovedDispatchOutcome.HOLD_SUSPENDED,
            dispatcherFor(storeFail, isAdminActive = { false }).dispatch { _, _ -> sends.incrementAndGet() },
        )
        assertEquals(0, sends.get())
    }

    @Test
    fun `Replacement in flight - new authorized removal E2 queued while E1 is on the wire survives E1 ACK, permanent 4xx, and transient failure`() = runBlocking {
        // Subcase A: E1 ACK with earlier-clock replacement E2 queued in flight -> E2 survives and delivers once.
        val e1 = PendingProtectionRemoved(1_766_000_900_000L, "enrol-A", "dev-A")
        val e2 = PendingProtectionRemoved(1_766_000_895_000L, "enrol-A", "dev-A") // earlier wall clock!
        val storeAck = InMemoryProtectionRemovedStore(e1)
        val sentA = mutableListOf<String>()
        assertEquals(
            ProtectionRemovedDispatchOutcome.SENT,
            dispatcherFor(storeAck, fromOnDisabled = true).dispatch { _, _ ->
                sentA += e1.eventId
                storeAck.setPending(e2)
            },
        )
        assertTrue(storeAck.isEventDelivered("enrol-A", e1.eventId))
        assertEquals("E2 must stay intact after E1 ACK", e2, storeAck.pending)
        assertEquals(
            ProtectionRemovedDispatchOutcome.SENT,
            dispatcherFor(storeAck).dispatch { _, _ -> sentA += e2.eventId },
        )
        assertEquals(listOf(e1.eventId, e2.eventId), sentA)
        assertNull(storeAck.pending)

        // Subcase B: E1 gets permanent 400 while E2 (same enrolment) is queued in flight -> E2 survives and delivers once.
        val e1Perm = PendingProtectionRemoved(1_766_000_910_000L, "enrol-A", "dev-A")
        val e2Perm = PendingProtectionRemoved(1_766_000_910_000L, "enrol-A", "dev-A")
        val storePerm = InMemoryProtectionRemovedStore(e1Perm)
        assertEquals(
            ProtectionRemovedDispatchOutcome.PERMANENT_FAILURE,
            dispatcherFor(storePerm, fromOnDisabled = true).dispatch { _, _ ->
                storePerm.setPending(e2Perm)
                throw httpError(400)
            },
        )
        assertTrue(storePerm.isEventRejected("enrol-A", e1Perm.eventId))
        assertFalse(storePerm.isEventDelivered("enrol-A", e1Perm.eventId))
        assertEquals("E2 must survive E1 permanent 4xx", e2Perm, storePerm.pending)
        assertEquals(
            ProtectionRemovedDispatchOutcome.SENT,
            dispatcherFor(storePerm).dispatch { _, _ -> },
        )
        assertTrue(storePerm.isEventDelivered("enrol-A", e2Perm.eventId))
        assertNull(storePerm.pending)

        // Subcase C: E1 gets IOException while E2 is queued in flight -> writes nothing, E2 stays intact.
        val e1Io = PendingProtectionRemoved(1_766_000_920_000L, "enrol-A", "dev-A")
        val e2Io = PendingProtectionRemoved(1_766_000_925_000L, "enrol-A", "dev-A")
        val storeIo = InMemoryProtectionRemovedStore(e1Io)
        assertEquals(
            ProtectionRemovedDispatchOutcome.RETRY,
            dispatcherFor(storeIo, fromOnDisabled = true).dispatch { _, _ ->
                storeIo.setPending(e2Io)
                throw IOException("timeout")
            },
        )
        assertEquals(e2Io, storeIo.pending)
        assertFalse(storeIo.isEventDelivered("enrol-A", e1Io.eventId))
        assertFalse(storeIo.isEventRejected("enrol-A", e1Io.eventId))
    }

    @Test
    fun `D3_1 - retryable vs permanent split is 103 retryable and 97 permanent over 400 to 599 and late failure never undoes ack`() = runBlocking {
        val retryable = (400..599).filter { ProtectionRemovedPolicy.isRetryableHttpStatus(it) }
        val permanent = (400..599).filterNot { ProtectionRemovedPolicy.isRetryableHttpStatus(it) }
        assertEquals("103 retryable across 400..599", 103, retryable.size)
        assertEquals("97 permanent across 400..599", 97, permanent.size)
        assertTrue(408 in retryable && 428 in retryable && 429 in retryable && 500 in retryable && 599 in retryable)
        assertTrue(400 in permanent && 401 in permanent && 403 in permanent && 404 in permanent && 422 in permanent)

        // Late permanent rejection must NEVER undo or shadow an already-recorded delivery ack.
        val e1 = PendingProtectionRemoved(1_766_001_000_000L, "enrol-A", "dev-A")
        val store = InMemoryProtectionRemovedStore(e1)
        assertTrue(store.recordSentAndClearIfMatches(e1))
        assertTrue(store.isEventDelivered("enrol-A", e1.eventId))
        store.recordRejectedAndClearIfMatches(e1)
        assertTrue("delivery ack must remain recorded after late failure", store.isEventDelivered("enrol-A", e1.eventId))
        assertFalse("late failure must not mark delivered event as rejected", store.isEventRejected("enrol-A", e1.eventId))

        // Re-queuing a permanently rejected eventId returns PERMANENT_FAILURE (not ALREADY_DONE) with 0 HTTP.
        val e2 = PendingProtectionRemoved(1_766_001_010_000L, "enrol-A", "dev-A")
        store.setPending(e2)
        val calls = AtomicInteger(0)
        assertEquals(
            ProtectionRemovedDispatchOutcome.PERMANENT_FAILURE,
            dispatcherFor(store).dispatch { _, _ -> calls.incrementAndGet(); throw httpError(404) },
        )
        assertEquals(1, calls.get())
        assertTrue(store.isEventRejected("enrol-A", e2.eventId))
        assertFalse(store.isEventDelivered("enrol-A", e2.eventId))

        store.setPending(e2)
        assertEquals(
            ProtectionRemovedDispatchOutcome.PERMANENT_FAILURE,
            dispatcherFor(store).dispatch { _, _ -> calls.incrementAndGet() },
        )
        assertEquals("already rejected eventId sends 0 extra HTTP", 1, calls.get())
        assertNull(store.pending)
    }

    @Test
    fun `D3_2 - active-only worker passes without direct pass or enable signal keep pending open across 25 passes`() = runBlocking {
        val e1 = PendingProtectionRemoved(1_766_001_100_000L, "enrol-A", "dev-A")
        val store = InMemoryProtectionRemovedStore(e1)
        val sends = AtomicInteger(0)
        val worker = dispatcherFor(store = store, isAdminActive = { true }, fromOnDisabled = false)

        repeat(25) { idx ->
            val outcome = worker.dispatch { _, _ -> sends.incrementAndGet() }
            assertEquals("D3.2 pass $idx must hold open with no time/pass-count expiry or forced send", ProtectionRemovedDispatchOutcome.HOLD_ADMIN_ACTIVE_UNCONFIRMED, outcome)
            assertTrue(outcome.keepsPendingOpen)
            assertNotNull(store.pending)
            assertEquals(0, sends.get())
        }
    }

    @Test
    fun `Supersession and suspension lifecycle - provably older clears, ambiguous suspends, inactive never lifts suspension, and replacement never inherits flags`() = runBlocking {
        // 1. Provably older (observedInactive == true) + unauthorized disable -> SUPERSEDED (cleared).
        val older = PendingProtectionRemoved(1_766_001_200_000L, "enrol-A", "dev-A", observedInactive = true)
        val store1 = InMemoryProtectionRemovedStore(older)
        assertEquals(UnauthorizedDisablePendingAction.SUPERSEDED, store1.handleUnauthorizedAdminDisabled("enrol-A"))
        assertNull(store1.pending)

        // 2. Ambiguous (observedInactive == false) + unauthorized disable -> SUSPENDED.
        val ambiguous = PendingProtectionRemoved(1_766_001_210_000L, "enrol-A", "dev-A", observedInactive = false)
        val store2 = InMemoryProtectionRemovedStore(ambiguous)
        assertEquals(UnauthorizedDisablePendingAction.SUSPENDED, store2.handleUnauthorizedAdminDisabled("enrol-A"))
        assertTrue(store2.pending!!.suspended)
        assertFalse(store2.pending!!.observedInactive)

        // 3. Inactive reading on suspended record persists observedInactive = true, NEVER lifts suspension, sends 0 HTTP.
        val sends = AtomicInteger(0)
        assertEquals(
            ProtectionRemovedDispatchOutcome.HOLD_SUSPENDED,
            dispatcherFor(store2, isAdminActive = { false }).dispatch { _, _ -> sends.incrementAndGet() },
        )
        assertEquals(0, sends.get())
        assertTrue("suspension must stay true after inactive reading", store2.pending!!.suspended)
        assertTrue("inactive observation must be stored on suspended record", store2.pending!!.observedInactive)

        // 4. Subsequent active reading after observedInactive on suspended record -> confirmed re-enable clears it!
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_ADMIN_REENABLED,
            dispatcherFor(store2, isAdminActive = { true }).dispatch { _, _ -> sends.incrementAndGet() },
        )
        assertEquals(0, sends.get())
        assertNull(store2.pending)

        // 5. Alternatively, a further unauthorized disable after inactive observation supersedes the suspended record.
        val ambig2 = PendingProtectionRemoved(1_766_001_220_000L, "enrol-A", "dev-A", observedInactive = true, suspended = true)
        val store3 = InMemoryProtectionRemovedStore(ambig2)
        assertEquals(UnauthorizedDisablePendingAction.SUPERSEDED, store3.handleUnauthorizedAdminDisabled("enrol-A"))
        assertNull(store3.pending)

        // 6. Replacement authorized removal NEVER inherits observedInactive or suspended from prior record.
        store2.setPending(ambig2)
        GuardianAdminOnDisabledCoordinator.handleSanctionedRemoval(
            outcome = AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL,
            removedAtMs = 1_766_001_230_000L,
            consumePinVerified = { true },
            readDeviceId = { "dev-A" },
            readEnrollmentKey = { "enrol-A" },
            resolvePinStatus = { ParentPinStatus.UNVERIFIABLE },
            enqueue = { store2.setPending(it) },
            sendNow = {},
        )
        assertNotNull(store2.pending)
        assertFalse("replacement must start with observedInactive=false", store2.pending!!.observedInactive)
        assertFalse("replacement must start with suspended=false", store2.pending!!.suspended)
    }

    @Test
    fun `Cross-enrolment and R1 unreadable-enrolment safety - known different stays untouched while null, blank, or throwing enrolment suspends without erasing`() = runBlocking {
        // Expectation change documented:
        // Previously null/""/"   " returned UNCHANGED_ENROLLMENT_UNKNOWN_OR_MISMATCH (leaving the
        // pending parent-removal notice eligible to send after an unauthorized disable).
        // Under R1: null, blank, or throwing enrolment read suspends ONLY the pending notice under
        // lock (never inferring a match, never erasing even when observedInactive=true, and never
        // affecting any replacement), while a known different enrolment stays untouched.

        // 1. Known different enrolment stays untouched (dispatcher drops on mismatch).
        val pendingA = PendingProtectionRemoved(1_766_001_300_000L, "enrol-A", "dev-A", observedInactive = true)
        val diffStore = InMemoryProtectionRemovedStore(pendingA)
        assertEquals(
            UnauthorizedDisablePendingAction.UNCHANGED_ENROLLMENT_UNKNOWN_OR_MISMATCH,
            diffStore.handleUnauthorizedAdminDisabled("enrol-B"),
        )
        assertEquals("known different enrolment must leave pending untouched", pendingA, diffStore.pending)
        assertFalse(diffStore.pending!!.suspended)

        // 2. Null, empty, whitespace, and throwing enrolment reads suspend (never erase/supersede),
        // blocking BOTH a subsequent inactive worker pass AND a direct pass, while tamper alert stays raised.
        val unreadableCases: List<Pair<String, () -> String?>> = listOf(
            "null" to { null },
            "empty" to { "" },
            "whitespace" to { "   " },
            "throwing" to { throw IllegalStateException("DataStore enrolment read failed") },
        )
        for ((label, enrolmentReader) in unreadableCases) {
            for (priorObservedInactive in listOf(false, true)) {
                val pending = PendingProtectionRemoved(
                    atMs = 1_766_001_310_000L,
                    enrollmentKey = "enrol-A",
                    deviceId = "dev-A",
                    observedInactive = priorObservedInactive,
                )
                val store = InMemoryProtectionRemovedStore(pending)
                val readValue = runCatching { enrolmentReader() }.getOrNull()
                val action = store.handleUnauthorizedAdminDisabled(readValue)
                assertEquals("R1 ($label, observedInactive=$priorObservedInactive) must suspend, not supersede/ignore", UnauthorizedDisablePendingAction.SUSPENDED, action)
                assertNotNull("R1 ($label): pending must NOT be erased", store.pending)
                assertTrue("R1 ($label): pending must be marked suspended", store.pending!!.suspended)
                assertEquals("R1 ($label): observedInactive must stay unchanged", priorObservedInactive, store.pending!!.observedInactive)

                val sends = AtomicInteger(0)
                // Subsequent inactive worker pass sends 0 HTTP and keeps suspended.
                assertEquals(
                    "R1 ($label): inactive worker pass must hold suspended",
                    ProtectionRemovedDispatchOutcome.HOLD_SUSPENDED,
                    dispatcherFor(store, isAdminActive = { false }, fromOnDisabled = false).dispatch { _, _ -> sends.incrementAndGet() },
                )
                // Subsequent direct pass sends 0 HTTP and keeps suspended.
                assertEquals(
                    "R1 ($label): direct pass must hold suspended",
                    ProtectionRemovedDispatchOutcome.HOLD_SUSPENDED,
                    dispatcherFor(store, isAdminActive = { false }, fromOnDisabled = true).dispatch { _, _ -> sends.incrementAndGet() },
                )
                assertEquals("R1 ($label): 0 HTTP sends after unreadable-enrolment tamper", 0, sends.get())

                // A later replacement event starts clean (unaffected by the earlier suspension).
                val replacement = PendingProtectionRemoved(1_766_001_320_000L, "enrol-A", "dev-A")
                store.setPending(replacement)
                assertFalse(store.pending!!.suspended)
                assertEquals(
                    ProtectionRemovedDispatchOutcome.SENT,
                    dispatcherFor(store, isAdminActive = { false }).dispatch { _, _ -> sends.incrementAndGet() },
                )
                assertEquals(1, sends.get())
            }
        }

        // 3. SharedPrefsProtectionRemovedStore enforces the exact same R1 behavior under lock.
        val spStore = TamperState.SharedPrefsProtectionRemovedStore(FakePrefs())
        val spPending = PendingProtectionRemoved(1_766_001_330_000L, "enrol-A", "dev-A", observedInactive = true)
        spStore.setPending(spPending)
        assertEquals(UnauthorizedDisablePendingAction.UNCHANGED_ENROLLMENT_UNKNOWN_OR_MISMATCH, spStore.handleUnauthorizedAdminDisabled("enrol-B"))
        assertFalse(spStore.readPending()!!.suspended)
        assertEquals(UnauthorizedDisablePendingAction.SUSPENDED, spStore.handleUnauthorizedAdminDisabled(null))
        assertTrue(spStore.readPending()!!.suspended)
        assertTrue(spStore.readPending()!!.observedInactive)
        // Confirmed match + observedInactive still supersedes cleanly.
        assertEquals(UnauthorizedDisablePendingAction.SUPERSEDED, spStore.handleUnauthorizedAdminDisabled("enrol-A"))
        assertNull(spStore.readPending())
    }

    @Test
    fun `SharedPrefsProtectionRemovedStore persists eventId, observedInactive, suspended, and bounded 16-entry sets across restart`() {
        val prefs = FakePrefs()
        val storeBeforeRestart = TamperState.SharedPrefsProtectionRemovedStore(prefs)
        val event = PendingProtectionRemoved(1_766_001_400_000L, "enrol-A", "dev-A")
        storeBeforeRestart.setPending(event)
        assertTrue(storeBeforeRestart.markObservedInactiveIfMatches(event))

        // Simulate process restart with a brand-new store instance over the same SharedPreferences.
        val storeAfterRestart = TamperState.SharedPrefsProtectionRemovedStore(prefs)
        val restored = storeAfterRestart.readPending()
        assertNotNull(restored)
        assertEquals(event.eventId, restored!!.eventId)
        assertTrue("observedInactive must survive restart", restored.observedInactive)
        assertFalse(restored.suspended)

        // Bound check: 20 delivered IDs keep the most recent 16 under enrol-A; separate rejected set keeps its own 16.
        val deliveredIds = (1..20).map { ProtectionRemovedEventId.generate() }
        for (id in deliveredIds) {
            storeAfterRestart.recordSentAndClearIfMatches(
                PendingProtectionRemoved(1_766_001_400_000L, "enrol-A", "dev-A", eventId = id),
                currentEnrollmentKey = "enrol-A",
            )
        }
        for (evicted in deliveredIds.take(4)) {
            assertFalse(storeAfterRestart.isEventDelivered("enrol-A", evicted))
        }
        for (kept in deliveredIds.drop(4)) {
            assertTrue(storeAfterRestart.isEventDelivered("enrol-A", kept))
            assertFalse(storeAfterRestart.isEventRejected("enrol-A", kept))
        }

        val rejectedId = ProtectionRemovedEventId.generate()
        storeAfterRestart.recordRejectedAndClearIfMatches(
            PendingProtectionRemoved(1_766_001_400_000L, "enrol-A", "dev-A", eventId = rejectedId),
            currentEnrollmentKey = "enrol-A",
        )
        assertTrue(storeAfterRestart.isEventRejected("enrol-A", rejectedId))
        assertFalse(storeAfterRestart.isEventDelivered("enrol-A", rejectedId))
    }

    @Test
    fun `SharedPrefsProtectionRemovedStore legacy upgrade mints persistent 128-bit eventId and clearForRepair sentinel blocks late writes`() {
        val prefs = FakePrefs(
            mutableMapOf(
                "protection_removed_pending_at_ms" to 1_766_001_500_000L,
                "protection_removed_pending_enrollment_key" to "enrol-legacy",
                "protection_removed_pending_device_id" to "dev-legacy",
            ),
        )
        val store = TamperState.SharedPrefsProtectionRemovedStore(prefs)
        val firstRead = store.readPending()
        assertNotNull(firstRead)
        assertEquals(ProtectionRemovedEventId.HEX_LENGTH, firstRead!!.eventId.length)

        // Second read after simulated restart sees the exact same persisted eventId.
        val restarted = TamperState.SharedPrefsProtectionRemovedStore(prefs)
        assertEquals(firstRead.eventId, restarted.readPending()!!.eventId)

        // clearForRepair wipes state and writes empty sentinel blocking a late in-flight write from enrol-legacy.
        restarted.clearForRepair()
        assertNull(restarted.readPending())
        assertFalse(
            "late write from old enrolment must be blocked even if caller passed stale enrolment key",
            restarted.recordSentAndClearIfMatches(firstRead, currentEnrollmentKey = "enrol-legacy"),
        )
        assertFalse(restarted.isEventDelivered("enrol-legacy", firstRead.eventId))

        // After savePairing sets active enrolment B, B events record normally while A remains blocked.
        restarted.setActiveEnrollmentKey("enrol-B")
        val eventB = PendingProtectionRemoved(1_766_001_500_000L, "enrol-B", "dev-B")
        restarted.setPending(eventB)
        assertFalse(restarted.recordSentAndClearIfMatches(firstRead, currentEnrollmentKey = "enrol-legacy"))
        assertTrue(restarted.recordSentAndClearIfMatches(eventB, currentEnrollmentKey = "enrol-B"))
        assertTrue(restarted.isEventDelivered("enrol-B", eventB.eventId))
        assertNull(restarted.readPending())
    }

    @Test
    fun `Legacy migration checklist - old sent_at_ms never proves delivery, timestamp alone never reconstructs, and failed persistence never dispatches under transient id`() = runBlocking {
        val t = 1_766_001_600_000L

        // 1. Eligible legacy pending record with old sent_at_ms == T and > T still migrates to a stable 128-bit eventId and delivers once.
        for (legacySentAtMs in listOf(0L, t - 1_000L, t, t + 5_000L)) {
            val prefs = FakePrefs(
                mutableMapOf(
                    "protection_removed_pending_at_ms" to t,
                    "protection_removed_pending_enrollment_key" to "enrol-mig",
                    "protection_removed_pending_device_id" to "dev-mig",
                    "protection_removed_sent_at_ms" to legacySentAtMs,
                ),
            )
            val store = TamperState.SharedPrefsProtectionRemovedStore(prefs)
            val migrated = store.readPending()
            assertNotNull("legacySentAtMs=$legacySentAtMs must still migrate eligible record", migrated)
            assertTrue(migrated!!.idPersisted)
            assertEquals(ProtectionRemovedEventId.HEX_LENGTH, migrated.eventId.length)

            // Stable across simulated process restart.
            val afterRestart = TamperState.SharedPrefsProtectionRemovedStore(prefs).readPending()
            assertEquals(migrated.eventId, afterRestart!!.eventId)

            val delivered = AtomicInteger(0)
            val dispatcher = ProtectionRemovedDispatcher(
                readPending = store::readPending,
                clearPendingIfMatches = store::clearPendingIfMatches,
                isEventDelivered = store::isEventDelivered,
                isEventRejected = store::isEventRejected,
                recordSentAndClearIfMatches = { store.recordSentAndClearIfMatches(it, "enrol-mig") },
                recordRejectedAndClearIfMatches = { store.recordRejectedAndClearIfMatches(it, "enrol-mig") },
                markObservedInactiveIfMatches = store::markObservedInactiveIfMatches,
                isPaired = { true },
                readDeviceId = { "dev-mig" },
                readEnrollmentKey = { "enrol-mig" },
                isAdminActive = { false },
                readPinStatus = { ParentPinStatus.SET },
                readPairingState = { PairingLifecycleState.PAIRED },
            )
            assertEquals(
                "legacy sent_at_ms=$legacySentAtMs alone must NOT prove delivery",
                ProtectionRemovedDispatchOutcome.SENT,
                dispatcher.dispatch { _, _ -> delivered.incrementAndGet() },
            )
            assertEquals(1, delivered.get())
            assertTrue(store.isEventDelivered("enrol-mig", migrated.eventId))
            assertNull(store.readPending())
        }

        // 2. Timestamp alone (missing enrollmentKey or deviceId, or only sent_at_ms) NEVER reconstructs a record.
        val incompleteCases = listOf(
            mutableMapOf<String, Any?>("protection_removed_pending_at_ms" to t),
            mutableMapOf<String, Any?>("protection_removed_pending_at_ms" to t, "protection_removed_pending_device_id" to "dev-mig"),
            mutableMapOf<String, Any?>("protection_removed_pending_at_ms" to t, "protection_removed_pending_enrollment_key" to "enrol-mig"),
            mutableMapOf<String, Any?>("protection_removed_sent_at_ms" to t),
        )
        for (backing in incompleteCases) {
            val store = TamperState.SharedPrefsProtectionRemovedStore(FakePrefs(backing))
            assertNull("incomplete legacy fields must never reconstruct a record: $backing", store.readPending())
        }

        // 3. Persistence failure during legacy migration MUST NOT dispatch under a fresh transient ID and MUST preserve legacy keys for retry.
        val failPrefs = FakePrefs(
            backing = mutableMapOf(
                "protection_removed_pending_at_ms" to t,
                "protection_removed_pending_enrollment_key" to "enrol-fail",
                "protection_removed_pending_device_id" to "dev-fail",
            ),
            failCommits = AtomicBoolean(true),
        )
        val failStore = TamperState.SharedPrefsProtectionRemovedStore(failPrefs)
        val unpersisted = failStore.readPending()
        assertNotNull(unpersisted)
        assertFalse("failed commit must report idPersisted=false", unpersisted!!.idPersisted)
        assertEquals("", unpersisted.eventId)

        val posts = AtomicInteger(0)
        val failDispatcher = ProtectionRemovedDispatcher(
            readPending = failStore::readPending,
            clearPendingIfMatches = failStore::clearPendingIfMatches,
            isEventDelivered = failStore::isEventDelivered,
            isEventRejected = failStore::isEventRejected,
            recordSentAndClearIfMatches = { failStore.recordSentAndClearIfMatches(it, "enrol-fail") },
            recordRejectedAndClearIfMatches = { failStore.recordRejectedAndClearIfMatches(it, "enrol-fail") },
            markObservedInactiveIfMatches = failStore::markObservedInactiveIfMatches,
            isPaired = { true },
            readDeviceId = { "dev-fail" },
            readEnrollmentKey = { "enrol-fail" },
            isAdminActive = { false },
            readPinStatus = { ParentPinStatus.SET },
            readPairingState = { PairingLifecycleState.PAIRED },
        )
        assertEquals(
            "migration write failure must hold with RETRY instead of dispatching under a transient ID",
            ProtectionRemovedDispatchOutcome.RETRY,
            failDispatcher.dispatch { _, _ -> posts.incrementAndGet() },
        )
        assertEquals(0, posts.get())
        assertEquals("legacy pending keys must stay intact for retry", t, failPrefs.backing["protection_removed_pending_at_ms"])

        // Once storage becomes writable, migration persists a stable 128-bit eventId and delivers once.
        failPrefs.failCommits.set(false)
        assertEquals(
            ProtectionRemovedDispatchOutcome.SENT,
            failDispatcher.dispatch { _, _ -> posts.incrementAndGet() },
        )
        assertEquals(1, posts.get())
        assertNull(failStore.readPending())
    }

    @Test
    fun `a notice is on the disk before its job is queued`() {
        val prefs = MemoryBeforeDiskFakePrefs(diskMap = mutableMapOf(), applyReachesDisk = false)
        val pending = PendingProtectionRemoved(atMs = 1_766_001_700_000L, enrollmentKey = "enrol-disk", deviceId = "dev-disk")
        TamperState.SharedPrefsProtectionRemovedStore(prefs).setPending(pending)
        val afterRestart = TamperState.SharedPrefsProtectionRemovedStore(prefs.recreateFromDisk()).readPending()
        assertEquals(pending.eventId, afterRestart?.eventId)
        assertEquals(pending.atMs, afterRestart?.atMs)
    }

    @Test
    fun `SharedPreferencesImpl memory-before-disk failed commit holds across separate same-process store instances and process recreation until durable recovery`() = runBlocking {
        val t = 1_766_001_700_000L
        val disk = mutableMapOf<String, Any?>(
            "protection_removed_pending_at_ms" to t,
            "protection_removed_pending_enrollment_key" to "enrol-disk",
            "protection_removed_pending_device_id" to "dev-disk",
        )
        val failDisk = AtomicBoolean(true)
        val memPrefs = MemoryBeforeDiskFakePrefs(diskMap = disk, failDiskWrites = failDisk)
        val posts = AtomicInteger(0)

        fun dispatcherOn(store: TamperState.SharedPrefsProtectionRemovedStore) = ProtectionRemovedDispatcher(
            readPending = store::readPending,
            clearPendingIfMatches = store::clearPendingIfMatches,
            isEventDelivered = store::isEventDelivered,
            isEventRejected = store::isEventRejected,
            recordSentAndClearIfMatches = { store.recordSentAndClearIfMatches(it, "enrol-disk") },
            recordRejectedAndClearIfMatches = { store.recordRejectedAndClearIfMatches(it, "enrol-disk") },
            markObservedInactiveIfMatches = store::markObservedInactiveIfMatches,
            isPaired = { true },
            readDeviceId = { "dev-disk" },
            readEnrollmentKey = { "enrol-disk" },
            isAdminActive = { false },
            readPinStatus = { ParentPinStatus.SET },
            readPairingState = { PairingLifecycleState.PAIRED },
        )

        // Pass 1: store1 tries to migrate -> memoryMap IS updated (like SharedPreferencesImpl), disk flush fails -> hold (RETRY, 0 HTTP).
        val store1 = TamperState.SharedPrefsProtectionRemovedStore(memPrefs)
        val read1 = store1.readPending()
        assertNotNull(read1)
        assertFalse("Pass 1 must report idPersisted=false on disk failure", read1!!.idPersisted)
        assertEquals("", read1.eventId)
        assertNotNull("fake must model SharedPreferencesImpl updating memory before disk result", memPrefs.memoryMap["protection_removed_pending_event_id"])
        assertNull("disk must NOT have unconfirmed eventId", disk["protection_removed_pending_event_id"])
        assertEquals(
            ProtectionRemovedDispatchOutcome.RETRY,
            dispatcherOn(store1).dispatch { _, _ -> posts.incrementAndGet() },
        )
        assertEquals(0, posts.get())

        // Pass 2: SEPARATE store instance sharing the SAME in-memory SharedPreferences while disk is STILL failing ->
        // MUST NOT treat the in-memory candidate as persisted and MUST NOT short-circuit commit() via equal value!
        val store2 = TamperState.SharedPrefsProtectionRemovedStore(memPrefs)
        val read2 = store2.readPending()
        assertNotNull(read2)
        assertFalse("Pass 2 (separate same-process store) must STILL report idPersisted=false", read2!!.idPersisted)
        assertEquals("", read2.eventId)
        assertNull("disk must STILL have no eventId", disk["protection_removed_pending_event_id"])
        assertEquals(
            ProtectionRemovedDispatchOutcome.RETRY,
            dispatcherOn(store2).dispatch { _, _ -> posts.incrementAndGet() },
        )
        assertEquals(0, posts.get())

        // Pass 3: Simulated process recreation from disk while disk is STILL failing -> still holds (RETRY, 0 HTTP), pending intact.
        val recreatedWhileFailing = memPrefs.recreateFromDisk()
        val store3 = TamperState.SharedPrefsProtectionRemovedStore(recreatedWhileFailing)
        val read3 = store3.readPending()
        assertNotNull(read3)
        assertFalse("Pass 3 (recreated from disk while failing) must report idPersisted=false", read3!!.idPersisted)
        assertEquals(
            ProtectionRemovedDispatchOutcome.RETRY,
            dispatcherOn(store3).dispatch { _, _ -> posts.incrementAndGet() },
        )
        assertEquals(0, posts.get())
        assertEquals("pending legacy record must not be lost on disk", t, disk["protection_removed_pending_at_ms"])

        // Pass 4: Disk writes recover -> same-process store4 commits a fresh 128-bit eventId durably to disk!
        failDisk.set(false)
        val store4 = TamperState.SharedPrefsProtectionRemovedStore(recreatedWhileFailing)
        val recovered = store4.readPending()
        assertNotNull(recovered)
        assertTrue("Pass 4 must succeed durably once disk recovers", recovered!!.idPersisted)
        assertEquals(ProtectionRemovedEventId.HEX_LENGTH, recovered.eventId.length)
        assertEquals("disk must now durably hold the exact recovered eventId", recovered.eventId, disk["protection_removed_pending_event_id"])

        // Pass 5: Another simulated process recreation from disk reads the EXACT same stable eventId and delivers ONCE.
        val recreatedAfterRecovery = recreatedWhileFailing.recreateFromDisk()
        val store5 = TamperState.SharedPrefsProtectionRemovedStore(recreatedAfterRecovery)
        val stableAfterRestart = store5.readPending()
        assertNotNull(stableAfterRestart)
        assertTrue(stableAfterRestart!!.idPersisted)
        assertEquals("recovered eventId must stay stable across process recreation", recovered.eventId, stableAfterRestart.eventId)
        assertEquals(
            ProtectionRemovedDispatchOutcome.SENT,
            dispatcherOn(store5).dispatch { _, _ -> posts.incrementAndGet() },
        )
        assertEquals(1, posts.get())
        assertTrue(store5.isEventDelivered("enrol-disk", recovered.eventId))
        assertNull(store5.readPending())
    }

    // ------------------------------------------------------------------------
    // Pre-send atomic gate fail-first regression suite
    // ------------------------------------------------------------------------

    // Contributed test fixture (SHA-256 9c263665e45329723d3848c5ba58118506833ffa238591013ec4012c548ba94f):
    // Mutant: the retry relies on its entry snapshot even after a newer store write.
    // A first transport failure must remain retryable. The second pass must recheck at handoff.
    private fun retryBoundary(direct: Boolean, change: String) = runBlocking {
        val a = PendingProtectionRemoved(1_766_000_810_001L, "enrol-A", "dev-A")
        val b = a.copy(eventId = ProtectionRemovedEventId.generate())
        assertNotEquals(a.eventId, b.eventId)
        val store = InMemoryProtectionRemovedStore(a)
        var attempts = 0
        val first = dispatcherFor(store, fromOnDisabled = true).dispatch { _, _ ->
            attempts++
            throw IOException("offline fixture")
        }
        assertEquals(ProtectionRemovedDispatchOutcome.RETRY, first)
        assertEquals("first post must actually fail in transport", 1, attempts)
        assertEquals(a, store.readPending())
        assertFalse(store.isEventDelivered("enrol-A", a.eventId))
        assertFalse(store.isEventRejected("enrol-A", a.eventId))
        var changed = false
        val retry = dispatcherFor(store, fromOnDisabled = direct, readPairingState = {
            if (!changed) {
                changed = true
                when (change) {
                    "suspend" -> store.handleUnauthorizedAdminDisabled(null)
                    "replace" -> store.setPending(b)
                    "clear" -> store.clearPending()
                    "keep" -> Unit
                    else -> error("unknown case")
                }
            }
            PairingLifecycleState.PAIRED
        }).dispatch { _, _ -> attempts++ }
        assertTrue(changed)
        assertEquals("transport attempts including original failure", if (change == "keep") 2 else 1, attempts)
        assertEquals(change == "keep", store.isEventDelivered("enrol-A", a.eventId))
        assertEquals(change == "keep", retry == ProtectionRemovedDispatchOutcome.SENT)
        assertFalse(store.isEventRejected("enrol-A", a.eventId))
        assertFalse(store.isEventDelivered("enrol-A", b.eventId))
        assertFalse(store.isEventRejected("enrol-A", b.eventId))
        when (change) {
            "suspend" -> {
                val surviving = store.readPending()
                assertTrue(a.sameEventAs(surviving))
                assertTrue(surviving?.suspended == true)
            }
            "replace" -> assertEquals(b, store.readPending())
            "clear" -> assertNull(store.readPending())
            "keep" -> {
                assertEquals(ProtectionRemovedDispatchOutcome.SENT, retry)
                assertNull(store.readPending())
            }
        }
        Unit
    }

    @Test fun retryBoundaryWorkerKeep() = retryBoundary(false, "keep")
    @Test fun retryBoundaryWorkerSuspend() = retryBoundary(false, "suspend")
    @Test fun retryBoundaryWorkerReplace() = retryBoundary(false, "replace")
    @Test fun retryBoundaryWorkerClear() = retryBoundary(false, "clear")
    @Test fun retryBoundaryDirectKeep() = retryBoundary(true, "keep")
    @Test fun retryBoundaryDirectSuspend() = retryBoundary(true, "suspend")
    @Test fun retryBoundaryDirectReplace() = retryBoundary(true, "replace")
    @Test fun retryBoundaryDirectClear() = retryBoundary(true, "clear")

    @Test
    fun `Pre-send shared-lock boundary - two SharedPrefsProtectionRemovedStore wrappers block stale transport on intervening suspend, cancel, repair, or re-pair`() = runBlocking {
        val cases = listOf("clear_repair", "repair_new_dev", "repair_same_dev_new_enrol", "cancel", "suspend")
        for (direct in listOf(false, true)) {
            for (kind in cases) {
                val sharedLock = Any()
                val prefs = FakePrefs()
                val writerStore = TamperState.SharedPrefsProtectionRemovedStore(prefs, sharedLock)
                val readerStore = TamperState.SharedPrefsProtectionRemovedStore(prefs, sharedLock)
                val eventA = PendingProtectionRemoved(1_766_001_800_000L, "enrol-A", "dev-A")
                val eventBNewDev = PendingProtectionRemoved(1_766_001_805_000L, "enrol-B", "dev-B")
                val eventBSameDev = PendingProtectionRemoved(1_766_001_805_000L, "enrol-B", "dev-A")
                writerStore.setActiveEnrollmentKey("enrol-A")
                writerStore.setPending(eventA)

                val activeEnrol = AtomicReference("enrol-A")
                val activeDev = AtomicReference("dev-A")
                val posts = AtomicInteger(0)
                var mutated = false

                val dispatcher = ProtectionRemovedDispatcher(
                    readPending = readerStore::readPending,
                    clearPendingIfMatches = readerStore::clearPendingIfMatches,
                    isEventDelivered = readerStore::isEventDelivered,
                    isEventRejected = readerStore::isEventRejected,
                    recordSentAndClearIfMatches = { readerStore.recordSentAndClearIfMatches(it, activeEnrol.get()) },
                    recordRejectedAndClearIfMatches = { readerStore.recordRejectedAndClearIfMatches(it, activeEnrol.get()) },
                    markObservedInactiveIfMatches = readerStore::markObservedInactiveIfMatches,
                    isPaired = { true },
                    // Mirrors ProtectionRemovedWorker's entry-captured closures; live state is tracked in activeDev/activeEnrol.
                    readDeviceId = { "dev-A" },
                    readEnrollmentKey = { "enrol-A" },
                    isAdminActive = { false },
                    fromOnDisabled = direct,
                    readPinStatus = { ParentPinStatus.SET },
                    readPairingState = {
                        if (!mutated) {
                            mutated = true
                            when (kind) {
                                "clear_repair" -> {
                                    activeEnrol.set("")
                                    writerStore.clearForRepair()
                                }
                                "repair_new_dev" -> {
                                    activeDev.set("dev-B")
                                    activeEnrol.set("enrol-B")
                                    writerStore.clearForRepair()
                                    writerStore.setActiveEnrollmentKey("enrol-B")
                                    writerStore.setPending(eventBNewDev)
                                }
                                "repair_same_dev_new_enrol" -> {
                                    activeEnrol.set("enrol-B")
                                    writerStore.clearForRepair()
                                    writerStore.setActiveEnrollmentKey("enrol-B")
                                    writerStore.setPending(eventBSameDev)
                                }
                                "cancel" -> writerStore.clearPending()
                                "suspend" -> writerStore.handleUnauthorizedAdminDisabled(null)
                            }
                        }
                        PairingLifecycleState.PAIRED
                    },
                    confirmPreSend = { expected ->
                        val liveEnrol = activeEnrol.get().takeIf { it.isNotBlank() }
                        readerStore.confirmPreSendEligibility(
                            expected = expected,
                            freshPairingState = if (liveEnrol != null) PairingLifecycleState.PAIRED else PairingLifecycleState.UNPAIRED,
                            freshDeviceId = activeDev.get(),
                            freshEnrollmentKey = liveEnrol,
                            hasDurableEnrollmentKey = liveEnrol != null,
                        )
                    },
                )

                val outcome = dispatcher.dispatch { _, _ -> posts.incrementAndGet() }
                assertTrue(mutated)
                assertEquals("direct=$direct kind=$kind must send 0 stale posts", 0, posts.get())
                assertNotEquals("direct=$direct kind=$kind must never return SENT", ProtectionRemovedDispatchOutcome.SENT, outcome)
                assertFalse("direct=$direct kind=$kind must not record old delivery", readerStore.isEventDelivered("enrol-A", eventA.eventId))
                when (kind) {
                    "suspend" -> {
                        val surviving = readerStore.readPending()
                        assertTrue(eventA.sameEventAs(surviving))
                        assertTrue(surviving?.suspended == true)
                    }
                    "repair_new_dev" -> assertEquals(eventBNewDev, readerStore.readPending())
                    "repair_same_dev_new_enrol" -> assertEquals(eventBSameDev, readerStore.readPending())
                    "clear_repair", "cancel" -> assertNull(readerStore.readPending())
                }
            }
        }
    }

    @Test
    fun `Pre-send wiring contract - AgentSettings confirms pre-send under transitionMutex before TamperState lock and ProtectionRemovedWorker wires confirmPreSend`() {
        val settingsSrc = File(locateAppDir(), "src/main/java/com/familyshield/agent/data/AgentSettings.kt").readText()
        val workerSrc = File(locateAppDir(), "src/main/java/com/familyshield/agent/security/ProtectionRemovedWorker.kt").readText()
        assertTrue(
            "AgentSettings must expose confirmProtectionRemovedPreSend under transitionMutex",
            settingsSrc.contains("suspend fun confirmProtectionRemovedPreSend(") &&
                settingsSrc.contains("TamperState.confirmProtectionRemovedPreSend("),
        )
        val confirmBody = settingsSrc
            .substringAfter("suspend fun confirmProtectionRemovedPreSend(")
            .substringBefore("suspend fun clearPairing()")
        assertTrue(
            "confirmProtectionRemovedPreSend must acquire transitionMutex before TamperState lock",
            confirmBody.contains("transitionMutex.withLock") &&
                confirmBody.indexOf("transitionMutex.withLock") < confirmBody.indexOf("TamperState.confirmProtectionRemovedPreSend("),
        )
        assertFalse(
            "confirmProtectionRemovedPreSend must not call enrollmentKey() (no non-reentrant lock or deviceId fallback)",
            confirmBody.contains("enrollmentKey("),
        )
        assertTrue(
            "ProtectionRemovedWorker must wire confirmPreSend to settings.confirmProtectionRemovedPreSend",
            workerSrc.contains("confirmPreSend =") &&
                workerSrc.contains("settings.confirmProtectionRemovedPreSend("),
        )
    }

    @Test
    fun `Pre-send active marker recovery - backfills durably on verified KEY_ENROLLMENT_KEY, holds across failed memory-before-disk commits, and rejects deviceId-only or repair sentinel`() = runBlocking {
        val t = 1_766_001_900_000L

        // 1. In-between savePairing(B) window: storedActive is still enrol-A, but fresh DataStore enrolment is enrol-B -> HOLD_RETRY, 0 HTTP.
        val inBetweenPrefs = FakePrefs()
        val inBetweenStore = TamperState.SharedPrefsProtectionRemovedStore(inBetweenPrefs)
        val eventA = PendingProtectionRemoved(t, "enrol-A", "dev-A")
        inBetweenStore.setActiveEnrollmentKey("enrol-A")
        inBetweenStore.setPending(eventA)
        assertEquals(
            PreSendGateDecision.HOLD_RETRY,
            inBetweenStore.confirmPreSendEligibility(
                expected = eventA,
                freshPairingState = PairingLifecycleState.PAIRED,
                freshDeviceId = "dev-A",
                freshEnrollmentKey = "enrol-B",
                hasDurableEnrollmentKey = true,
            ),
        )

        // 2. Explicit "" repair sentinel (from clearForRepair): NEVER backfilled -> HOLD_RETRY, 0 HTTP.
        val sentinelPrefs = FakePrefs()
        val sentinelStore = TamperState.SharedPrefsProtectionRemovedStore(sentinelPrefs)
        sentinelStore.clearForRepair()
        sentinelStore.setPending(eventA)
        assertEquals(
            PreSendGateDecision.HOLD_RETRY,
            sentinelStore.confirmPreSendEligibility(
                expected = eventA,
                freshPairingState = PairingLifecycleState.PAIRED,
                freshDeviceId = "dev-A",
                freshEnrollmentKey = "enrol-A",
                hasDurableEnrollmentKey = true,
            ),
        )
        assertEquals("repair sentinel must remain empty", "", sentinelPrefs.backing["protection_removed_active_enrollment_key"])

        // 3. Legacy device-ID-only fallback (absent active marker + hasDurableEnrollmentKey=false):
        // NEVER infer continuity from deviceId alone, NEVER backfill, preserve pending!
        val devOnlyPrefs = FakePrefs()
        val devOnlyStore = TamperState.SharedPrefsProtectionRemovedStore(devOnlyPrefs)
        val devOnlyEvent = PendingProtectionRemoved(t, "dev-legacy", "dev-legacy")
        devOnlyStore.setPending(devOnlyEvent)
        assertEquals(
            PreSendGateDecision.HOLD_RETRY,
            devOnlyStore.confirmPreSendEligibility(
                expected = devOnlyEvent,
                freshPairingState = PairingLifecycleState.PAIRED,
                freshDeviceId = "dev-legacy",
                freshEnrollmentKey = "dev-legacy",
                hasDurableEnrollmentKey = false,
            ),
        )
        assertNull("must never backfill active marker without durable KEY_ENROLLMENT_KEY", devOnlyPrefs.backing["protection_removed_active_enrollment_key"])
        assertEquals(devOnlyEvent, devOnlyStore.readPending())

        // 4. Absent active marker with verified durable KEY_ENROLLMENT_KEY under MemoryBeforeDiskFakePrefs:
        // holds across Pass 1, Pass 2 (separate same-process store), and Pass 3 (process recreation from disk)
        // while disk fails; then backfills durably on recovery and delivers once after another restart!
        val disk = mutableMapOf<String, Any?>(
            "protection_removed_pending_at_ms" to t,
            "protection_removed_pending_enrollment_key" to "enrol-up",
            "protection_removed_pending_device_id" to "dev-up",
            "protection_removed_pending_event_id" to eventA.eventId,
        )
        val failDisk = AtomicBoolean(true)
        val memPrefs = MemoryBeforeDiskFakePrefs(diskMap = disk, failDiskWrites = failDisk)
        val posts = AtomicInteger(0)

        fun dispatcherOn(store: TamperState.SharedPrefsProtectionRemovedStore, direct: Boolean = false) = ProtectionRemovedDispatcher(
            readPending = store::readPending,
            clearPendingIfMatches = store::clearPendingIfMatches,
            isEventDelivered = store::isEventDelivered,
            isEventRejected = store::isEventRejected,
            recordSentAndClearIfMatches = { store.recordSentAndClearIfMatches(it, "enrol-up") },
            recordRejectedAndClearIfMatches = { store.recordRejectedAndClearIfMatches(it, "enrol-up") },
            markObservedInactiveIfMatches = store::markObservedInactiveIfMatches,
            isPaired = { true },
            readDeviceId = { "dev-up" },
            readEnrollmentKey = { "enrol-up" },
            isAdminActive = { false },
            fromOnDisabled = direct,
            readPinStatus = { ParentPinStatus.SET },
            readPairingState = { PairingLifecycleState.PAIRED },
            confirmPreSend = { expected ->
                store.confirmPreSendEligibility(
                    expected = expected,
                    freshPairingState = PairingLifecycleState.PAIRED,
                    freshDeviceId = "dev-up",
                    freshEnrollmentKey = "enrol-up",
                    hasDurableEnrollmentKey = true,
                )
            },
        )

        // Pass 1: backfill disk commit fails -> HOLD_RETRY, 0 HTTP, pending preserved.
        val s1 = TamperState.SharedPrefsProtectionRemovedStore(memPrefs)
        assertEquals(ProtectionRemovedDispatchOutcome.RETRY, dispatcherOn(s1).dispatch { _, _ -> posts.incrementAndGet() })
        assertEquals(0, posts.get())
        assertNull("disk must not have unconfirmed active marker", disk["protection_removed_active_enrollment_key"])

        // Pass 2: separate same-process store sharing memoryMap while disk still fails -> STILL holds!
        val s2 = TamperState.SharedPrefsProtectionRemovedStore(memPrefs)
        assertEquals(ProtectionRemovedDispatchOutcome.RETRY, dispatcherOn(s2).dispatch { _, _ -> posts.incrementAndGet() })
        assertEquals(0, posts.get())
        assertNull(disk["protection_removed_active_enrollment_key"])

        // Pass 3: simulated process recreation from disk while disk still fails -> STILL holds!
        val recreatedFail = memPrefs.recreateFromDisk()
        val s3 = TamperState.SharedPrefsProtectionRemovedStore(recreatedFail)
        assertEquals(ProtectionRemovedDispatchOutcome.RETRY, dispatcherOn(s3).dispatch { _, _ -> posts.incrementAndGet() })
        assertEquals(0, posts.get())
        assertNotNull("pending event must not be discarded while active marker backfill fails", s3.readPending())

        // Pass 4: disk recovers -> backfill commits durably and worker pass delivers once (positive control with observedInactive flip)!
        failDisk.set(false)
        val s4 = TamperState.SharedPrefsProtectionRemovedStore(recreatedFail)
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, dispatcherOn(s4, direct = false).dispatch { _, _ -> posts.incrementAndGet() })
        assertEquals(1, posts.get())
        assertEquals("enrol-up", disk["protection_removed_active_enrollment_key"])
        assertNull(s4.readPending())

        // Pass 5: fresh process from disk sees durable active marker and delivers a new direct-path event once!
        val recreatedOk = recreatedFail.recreateFromDisk()
        val s5 = TamperState.SharedPrefsProtectionRemovedStore(recreatedOk)
        val directEvent = PendingProtectionRemoved(t + 10_000L, "enrol-up", "dev-up")
        s5.setPending(directEvent)
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, dispatcherOn(s5, direct = true).dispatch { _, _ -> posts.incrementAndGet() })
        assertEquals(2, posts.get())
        assertTrue(s5.isEventDelivered("enrol-up", directEvent.eventId))
        assertNull(s5.readPending())
    }

    // ------------------------------------------------------------------------
    // Legacy-bound notices: the device id alone never proves the enrolment.
    // ------------------------------------------------------------------------

    @Test
    fun `Tamper without a durable key suspends and never supersedes, in both observed-inactive states`() {
        val legacy = PendingProtectionRemoved(1_766_300_000_000L, "dev-L", "dev-L")
        val durable = PendingProtectionRemoved(1_766_300_000_000L, "enrol-K", "dev-L")
        for (observedInactive in listOf(false, true)) {
            // (queued notice, key handed in by the caller): device id only on either side, or on both.
            for ((queued, current) in listOf(legacy to "dev-L", legacy to "enrol-K", durable to "dev-L", durable to null)) {
                val label = "queued=${queued.enrollmentKey} current=$current observedInactive=$observedInactive"
                val pending = queued.copy(observedInactive = observedInactive)
                val memory = InMemoryProtectionRemovedStore(pending)
                val disk = TamperState.SharedPrefsProtectionRemovedStore(FakePrefs()).apply { setPending(pending) }
                assertEquals(label, UnauthorizedDisablePendingAction.SUSPENDED, memory.handleUnauthorizedAdminDisabled(current))
                assertEquals(label, UnauthorizedDisablePendingAction.SUSPENDED, disk.handleUnauthorizedAdminDisabled(current))
                for (kept in listOf(memory.readPending(), disk.readPending())) {
                    assertEquals(label, pending.copy(suspended = true), kept)
                }
            }
        }
    }

    @Test
    fun `Tamper control - a proven same durable key supersedes when observed inactive and suspends otherwise`() {
        for ((observedInactive, expected) in listOf(
            true to UnauthorizedDisablePendingAction.SUPERSEDED,
            false to UnauthorizedDisablePendingAction.SUSPENDED,
        )) {
            val pending = PendingProtectionRemoved(1_766_300_000_000L, "enrol-K", "dev-L", observedInactive = observedInactive)
            val disk = TamperState.SharedPrefsProtectionRemovedStore(FakePrefs()).apply { setPending(pending) }
            assertEquals(expected, InMemoryProtectionRemovedStore(pending).handleUnauthorizedAdminDisabled("enrol-K"))
            assertEquals(expected, disk.handleUnauthorizedAdminDisabled("enrol-K"))
        }
    }

    @Test
    fun `Queued legacy record is held unchanged on every pass, and still ends on re-enable, unpair or another device`() = runBlocking {
        val legacy = PendingProtectionRemoved(1_766_300_000_000L, "dev-L", "dev-L", observedInactive = true)
        val posts = AtomicInteger(0)
        for (currentKey in listOf("enrol-K", "dev-L", null)) {
            val store = InMemoryProtectionRemovedStore(legacy)
            for (direct in listOf(true, false, false)) {
                val outcome = dispatcherFor(
                    store,
                    readDeviceId = { "dev-L" },
                    readEnrollmentKey = { currentKey },
                    fromOnDisabled = direct,
                ).dispatch { _, _ -> posts.incrementAndGet() }
                assertEquals("current=$currentKey", "HOLD_LEGACY_BOUND", outcome.name)
                assertTrue(outcome.keepsPendingOpen)
                assertEquals(legacy, store.readPending())
            }
        }

        val reenabled = InMemoryProtectionRemovedStore(legacy)
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_ADMIN_REENABLED,
            dispatcherFor(reenabled, readDeviceId = { "dev-L" }, readEnrollmentKey = { "enrol-K" }, isAdminActive = { true })
                .dispatch { _, _ -> posts.incrementAndGet() },
        )
        val unpaired = InMemoryProtectionRemovedStore(legacy)
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_NOT_PAIRED,
            dispatcherFor(unpaired, readDeviceId = { null }, readEnrollmentKey = { null }, readPairingState = { PairingLifecycleState.UNPAIRED })
                .dispatch { _, _ -> posts.incrementAndGet() },
        )
        val otherDevice = InMemoryProtectionRemovedStore(legacy)
        assertEquals(
            ProtectionRemovedDispatchOutcome.DROP_ENROLLMENT_MISMATCH,
            dispatcherFor(otherDevice, readDeviceId = { "dev-new" }, readEnrollmentKey = { "enrol-new" })
                .dispatch { _, _ -> posts.incrementAndGet() },
        )
        for (store in listOf(reenabled, unpaired, otherDevice)) assertNull(store.readPending())
        assertEquals(0, posts.get())
    }

    @Test
    fun `Durable-key wiring - the tamper branch and the worker never pass the device id as the enrolment`() {
        val dir = File(locateAppDir(), "src/main/java/com/familyshield/agent/security")
        val tamperBranch = File(dir, "GuardianAdminReceiver.kt").readText()
            .substringAfter("AdminDisabledOutcome.TAMPER_ALERT ->", missingDelimiterValue = "")
        assertTrue(tamperBranch.contains(".durableEnrollmentKeySync()"))
        assertFalse(tamperBranch.contains(".enrollmentKeySync()"))
        val worker = File(dir, "ProtectionRemovedWorker.kt").readText()
        assertTrue(worker.contains("settings.durableEnrollmentKey()"))
        assertFalse(worker.contains("settings.enrollmentKey()"))
    }
}
