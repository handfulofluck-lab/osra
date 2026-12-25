package com.familyshield.agent.security

import android.content.SharedPreferences
import com.familyshield.agent.services.AccessibilityGuardPinGate
import com.familyshield.agent.setup.PairingLifecycleState
import com.familyshield.agent.setup.RepairHandoffEngine
import com.familyshield.agent.setup.RepairHandoffStorage
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import javax.xml.parsers.DocumentBuilderFactory
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Comprehensive behavioral verification suite for the PIN and removal paths:
 * - A2: behavioral JVM coverage of AccessibilityGuardPinGate (replaces private service check)
 * - W1: PIN save read-back equality check (stale previous hash and empty read-back)
 * - P1a: unreadable store alone with absent marker & explicit setupCompletedOnce=false
 * - P2c: throwing setup-completed lookup defaults fail-closed to UNVERIFIABLE
 * - H2: RepairHandoffEngine with blank active identity under PAIRED / PAIRING_REQUIRED
 * - Optional A1: TamperGuardPinGatePolicy.handleContinueSubmit + both activity guards intact
 * - N1: ProtectionRemovedDispatcher single snapshot, UNVERIFIABLE RETRY, all drop & recovery rules
 * - N2: GuardianAdminOnDisabledCoordinator once-only consumption, queue-without-send, conditions (a)-(c)
 * - N3: monotonic 60s per-identity failed marker repair cooldown (status never cached)
 * - 7-locale XML strings, ScrollView, RTL TEXT_DIRECTION_LOCALE, and single-snapshot :888
 */
class PinFollowupTest {

    private class FakePrefs(
        val backing: MutableMap<String, Any?> = mutableMapOf(),
        val unavailable: AtomicBoolean = AtomicBoolean(false),
        val overrideReadValue: AtomicReference<String?> = AtomicReference(null),
        val useOverrideRead: AtomicBoolean = AtomicBoolean(false),
    ) : SharedPreferences {
        override fun getAll(): MutableMap<String, *> {
            if (unavailable.get()) throw IllegalStateException("keystore unavailable")
            return HashMap(backing)
        }
        override fun getString(key: String?, defValue: String?): String? {
            if (unavailable.get()) throw IllegalStateException("keystore unavailable")
            if (useOverrideRead.get() && key == SecureStore.KEY_PARENT_PIN) {
                return overrideReadValue.get() ?: defValue
            }
            return (backing[key] as? String) ?: defValue
        }
        override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? = defValues
        override fun getInt(key: String?, defValue: Int): Int = (backing[key] as? Int) ?: defValue
        override fun getLong(key: String?, defValue: Long): Long = (backing[key] as? Long) ?: defValue
        override fun getFloat(key: String?, defValue: Float): Float = (backing[key] as? Float) ?: defValue
        override fun getBoolean(key: String?, defValue: Boolean): Boolean = (backing[key] as? Boolean) ?: defValue
        override fun contains(key: String?): Boolean {
            if (unavailable.get()) throw IllegalStateException("keystore unavailable")
            return backing.containsKey(key)
        }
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
                if (unavailable.get()) throw IllegalStateException("keystore unavailable")
                if (cleared) backing.clear()
                pending.forEach { (k, v) -> if (v == null) backing.remove(k) else backing[k] = v }
                return true
            }
            override fun apply() { commit() }
        }
    }

    private fun buildSecureStore(prefs: FakePrefs): SecureStore = SecureStore {
        SecureStoreOpener<SharedPreferences>(
            openEncrypted = {
                if (prefs.unavailable.get()) throw IllegalStateException("keystore unavailable")
                prefs
            },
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
    // A2: Behavioral JVM coverage of AccessibilityGuardPinGate (priority #1)
    // ------------------------------------------------------------------------

    @Test
    fun `A2 - AccessibilityGuardPinGate guards protected screen and cover on UNVERIFIABLE and stands down only on CONFIRMED_ABSENT or grace`() {
        // 1. PIN set -> store becomes unreadable -> both screen guard and cover MUST stay active!
        val prefs = FakePrefs()
        val marker = InMemoryParentPinMarkerStore()
        val pinStore = ParentPinStore(buildSecureStore(prefs), marker) { false }
        assertTrue(pinStore.set("4829", deviceId = "dev-a2"))

        prefs.unavailable.set(true)
        assertTrue(
            "A2: settings guard must stay active when PIN store is unreadable",
            AccessibilityGuardPinGate.shouldGuardScreen(
                screen = TamperScreen.APP_INFO,
                pinStore = pinStore,
                deviceId = "dev-a2",
                setupCompleted = true,
                graceUntilMs = 0L,
                nowMs = 10_000L,
            ),
        )
        assertTrue(
            "A2: guard cover must stay active when PIN store is unreadable",
            AccessibilityGuardPinGate.isGuardCoverActive(
                pinStore = pinStore,
                deviceId = "dev-a2",
                setupCompleted = true,
                graceUntilMs = 0L,
                nowMs = 10_000L,
            ),
        )

        // 2. P2: readable store with lost hash + marker present -> both screen guard and cover MUST stay active!
        val p2Prefs = FakePrefs() // readable, empty
        val p2Marker = InMemoryParentPinMarkerStore(initialPresent = true, initialDeviceId = "dev-p2")
        val p2Store = ParentPinStore(buildSecureStore(p2Prefs), p2Marker) { false }
        assertTrue(
            "A2 P2: settings guard must stay active when hash is lost with marker present",
            AccessibilityGuardPinGate.shouldGuardScreen(
                screen = TamperScreen.DEACTIVATE_ADMIN,
                pinStore = p2Store,
                deviceId = "dev-p2",
                setupCompleted = false,
                graceUntilMs = 0L,
                nowMs = 10_000L,
            ),
        )
        assertTrue(
            "A2 P2: guard cover must stay active when hash is lost with marker present",
            AccessibilityGuardPinGate.isGuardCoverActive(
                pinStore = p2Store,
                deviceId = "dev-p2",
                setupCompleted = false,
                graceUntilMs = 0L,
                nowMs = 10_000L,
            ),
        )

        // 3. Control (P3): readable store, no hash, no marker, setup never completed -> no guard, no cover.
        val p3Store = ParentPinStore(buildSecureStore(FakePrefs()), InMemoryParentPinMarkerStore()) { false }
        assertFalse(
            "A2 control: first setup with confirmed-absent PIN must not guard",
            AccessibilityGuardPinGate.shouldGuardScreen(
                screen = TamperScreen.APP_INFO,
                pinStore = p3Store,
                deviceId = null,
                setupCompleted = false,
                graceUntilMs = 0L,
                nowMs = 10_000L,
            ),
        )
        assertFalse(
            "A2 control: first setup with confirmed-absent PIN must not cover",
            AccessibilityGuardPinGate.isGuardCoverActive(
                pinStore = p3Store,
                deviceId = null,
                setupCompleted = false,
                graceUntilMs = 0L,
                nowMs = 10_000L,
            ),
        )

        // 4. Grace window stands down cleanly.
        assertFalse(
            AccessibilityGuardPinGate.shouldGuardScreen(
                screen = TamperScreen.APP_INFO,
                pinStore = pinStore,
                deviceId = "dev-a2",
                setupCompleted = true,
                graceUntilMs = 20_000L,
                nowMs = 10_000L,
            ),
        )

        // 5. AccessibilityMonitorService delegates directly to AccessibilityGuardPinGate with 0 isConfigured() calls.
        val a11ySrc = File(locateAppDir(), "src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()
        assertEquals(2, Regex("""AccessibilityGuardPinGate\.shouldGuardScreen\(""").findAll(a11ySrc).count())
        assertEquals(1, Regex("""AccessibilityGuardPinGate\.isGuardCoverActive\(""").findAll(a11ySrc).count())
        assertFalse(a11ySrc.contains("pinStore.isConfigured()"))
    }

    // ------------------------------------------------------------------------
    // W1, P1a, P2c, H2, and optional A1 mutant-killing behavioral controls
    // ------------------------------------------------------------------------

    @Test
    fun `W1 - PIN save read-back mismatch (previous hash or empty) fails set(), skips marker commit, and preserves wrong-try debt`() {
        val w1Prefs = FakePrefs(
            backing = mutableMapOf(
                SecureStore.KEY_PARENT_PIN to ParentPin.hash("1111"),
                PinAttemptStore.KEY_FAILURES to "5",
            ),
            overrideReadValue = AtomicReference(ParentPin.hash("1111")),
            useOverrideRead = AtomicBoolean(true),
        )
        val w1Secure = buildSecureStore(w1Prefs)
        val w1Marker = InMemoryParentPinMarkerStore()
        val w1Store = ParentPinStore(w1Secure, w1Marker) { false }
        val w1Attempts = PinAttemptStore(object : PinAttemptStorage {
            override fun get(key: String): String? = w1Secure.getString(key)
            override fun put(key: String, value: String?) = w1Secure.putString(key, value)
        })

        // Case 1: commit() returns true & readable, but read-back returns previous hash.
        assertFalse("W1: mismatched previous hash read-back must fail set()", w1Store.set("4829", deviceId = "dev-w1"))
        assertEquals("W1: 0 marker commits on mismatched read-back", 0, w1Marker.commitCalls)
        assertFalse(w1Marker.readMarker().present)
        assertEquals("W1: wrong-try debt must NOT be cleared on failed set()", 5, w1Attempts.read().failures)

        // Case 2: commit() returns true & readable, but read-back returns empty/null.
        w1Prefs.overrideReadValue.set(null)
        assertFalse("W1: empty read-back must fail set()", w1Store.set("4829", deviceId = "dev-w1"))
        assertEquals(0, w1Marker.commitCalls)
        assertEquals(5, w1Attempts.read().failures)
    }

    @Test
    fun `P1a - unreadable store alone with absent marker and explicit setupCompletedOnce=false stays UNVERIFIABLE`() {
        val p1aPrefs = FakePrefs(unavailable = AtomicBoolean(true))
        val p1aMarker = InMemoryParentPinMarkerStore(initialPresent = false)
        val p1aStore = ParentPinStore(buildSecureStore(p1aPrefs), p1aMarker) { false }

        val status = p1aStore.resolveStatus(deviceId = "dev-p1a", setupCompletedOnce = false)
        assertEquals("P1a: unreadable store alone must be UNVERIFIABLE", ParentPinStatus.UNVERIFIABLE, status)
        assertTrue(status.guardsArmed)
        assertFalse(p1aStore.verify("4829"))
        assertFalse(p1aStore.set("4829", deviceId = "dev-p1a"))
        assertEquals(0, p1aMarker.commitCalls)
    }

    @Test
    fun `P2c - throwing setup-completed lookup with readable empty store and absent marker fails closed to UNVERIFIABLE`() {
        val p2cStore = ParentPinStore(buildSecureStore(FakePrefs()), InMemoryParentPinMarkerStore()) {
            throw IllegalStateException("setup completion prefs I/O failure")
        }
        assertEquals(
            "P2c: throwing setup-completed check must default to completed -> UNVERIFIABLE",
            ParentPinStatus.UNVERIFIABLE,
            p2cStore.resolveStatus(deviceId = "dev-p2c", setupCompletedOnce = null),
        )
    }

    @Test
    fun `H2 - RepairHandoffEngine with blank active identity under PAIRED and PAIRING_REQUIRED preserves pending marker`() = runBlocking {
        val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            for (state in listOf(PairingLifecycleState.PAIRED, PairingLifecycleState.PAIRING_REQUIRED)) {
                for (blankId in listOf("", "   ", null)) {
                    val pending = AtomicReference<String?>("device:dev-A")
                    val clears = AtomicInteger(0)
                    val storage = object : RepairHandoffStorage {
                        override fun readPendingIdentity(): String? = pending.get()
                        override fun writePendingIdentity(pairingIdentity: String): Boolean { pending.set(pairingIdentity); return true }
                        override fun clearPending(): Boolean { pending.set(null); return true }
                    }
                    val engine = RepairHandoffEngine(
                        appScope = appScope,
                        storage = storage,
                        currentPairingIdentity = { blankId },
                        sendUnpairedAlert = {},
                        clearPairing = { clears.incrementAndGet() },
                        classifyPairingState = { state },
                    )
                    assertFalse("H2: blank identity=$blankId under $state must return false", engine.recoverPendingIfNeeded())
                    assertEquals(0, clears.get())
                    assertEquals("H2: pending marker must stay intact", "device:dev-A", pending.get())
                }
            }
        } finally {
            appScope.cancel()
        }
    }

    @Test
    fun `A1 optional behavioral check - Continue submit returns UNVERIFIABLE_HOLD without counting attempt when store fails before or during verify`() {
        val prefs = FakePrefs()
        val marker = InMemoryParentPinMarkerStore()
        val pinStore = ParentPinStore(buildSecureStore(prefs), marker) { false }
        assertTrue(pinStore.set("4829", deviceId = "dev-a1"))

        // 1. Store fails BEFORE Continue tap -> returns UNVERIFIABLE_HOLD for both wrong and right PIN.
        prefs.unavailable.set(true)
        for (entered in listOf("9999", "4829")) {
            val outcome = TamperGuardPinGatePolicy.handleContinueSubmit(
                isLocked = false,
                resolvePinStatus = { pinStore.resolveStatus("dev-a1", setupCompletedOnce = true) },
                verifyPin = { pinStore.verify(entered) },
            )
            assertEquals(TamperGuardPinGatePolicy.ContinueOutcome.UNVERIFIABLE_HOLD, outcome)
        }

        // 2. Store recovers via reopenIfUnreadable(), then fails MID-verify (after pre-verify status check saw SET) -> second check catches UNVERIFIABLE_HOLD!
        prefs.unavailable.set(false)
        assertTrue(pinStore.reopenIfUnreadable())
        assertEquals(ParentPinStatus.SET, pinStore.resolveStatus("dev-a1", setupCompletedOnce = true))
        val midVerifyOutcome = TamperGuardPinGatePolicy.handleContinueSubmit(
            isLocked = false,
            resolvePinStatus = { pinStore.resolveStatus("dev-a1", setupCompletedOnce = true) },
            verifyPin = {
                prefs.unavailable.set(true)
                pinStore.verify("4829")
            },
        )
        assertEquals(TamperGuardPinGatePolicy.ContinueOutcome.UNVERIFIABLE_HOLD, midVerifyOutcome)

        // Confirm BOTH checks remain present in TamperGuardActivity.kt.
        val gateSrc = File(locateAppDir(), "src/main/java/com/familyshield/agent/security/TamperGuardActivity.kt").readText()
        val clickBody = gateSrc.substringAfter("unlock.setOnClickListener {").substringBefore("back.setOnClickListener")
        assertTrue(clickBody.contains("if (currentStatus == ParentPinStatus.UNVERIFIABLE)"))
        assertTrue(clickBody.contains("if (resolveGatePinStatus() == ParentPinStatus.UNVERIFIABLE)"))
    }

    // ------------------------------------------------------------------------
    // N1 & N2: Reporting paths
    // ------------------------------------------------------------------------

    @Test
    fun `N1 - ProtectionRemovedDispatcher uses single snapshot, retries on UNVERIFIABLE or uncertain identity, and enforces all drop and once-only delivery rules`() = runBlocking {
        val original = PendingProtectionRemoved(atMs = 1_765_000_000_000L, enrollmentKey = "ek-1", deviceId = "dev-1")
        val currentPinStatus = AtomicReference(ParentPinStatus.UNVERIFIABLE)
        val currentPairingState = AtomicReference(PairingLifecycleState.PAIRED)
        val currentDeviceId = AtomicReference<String?>("dev-1")
        val currentEnrollmentKey = AtomicReference<String?>("ek-1")
        val adminActive = AtomicBoolean(false)
        val store = InMemoryProtectionRemovedStore(
            initialPending = original,
            readCurrentEnrollmentKey = { currentEnrollmentKey.get() },
        )
        val postCalls = AtomicInteger(0)
        val pinStatusReads = AtomicInteger(0)

        fun buildDispatcher() = ProtectionRemovedDispatcher(
            readPending = store::readPending,
            clearPendingIfMatches = store::clearPendingIfMatches,
            isEventDelivered = store::isEventDelivered,
            isEventRejected = store::isEventRejected,
            recordSentAndClearIfMatches = { store.recordSentAndClearIfMatches(it) },
            recordRejectedAndClearIfMatches = { store.recordRejectedAndClearIfMatches(it) },
            markObservedInactiveIfMatches = store::markObservedInactiveIfMatches,
            isPaired = { currentPairingState.get() == PairingLifecycleState.PAIRED },
            readDeviceId = { currentDeviceId.get() },
            readEnrollmentKey = { currentEnrollmentKey.get() },
            isAdminActive = { adminActive.get() },
            readPinStatus = { pinStatusReads.incrementAndGet(); currentPinStatus.get() },
            readPairingState = { currentPairingState.get() },
        )

        // 1. UNVERIFIABLE with matching identity -> RETRY, 0 HTTP, pending preserved, single PIN status read.
        assertEquals(ProtectionRemovedDispatchOutcome.RETRY, buildDispatcher().dispatch { _, _ -> postCalls.incrementAndGet() })
        assertEquals(0, postCalls.get())
        assertEquals(1, pinStatusReads.get())
        assertTrue(store.pending?.sameEventAs(original) == true)
        assertTrue("inactive observation is persisted on matching eventId", store.pending?.observedInactive == true)

        // 2. UNVERIFIABLE with blank/unavailable identity -> RETRY, 0 HTTP, NEVER dropped as DROP_PIN_NOT_CONFIGURED!
        currentDeviceId.set(null)
        currentEnrollmentKey.set(null)
        assertEquals(ProtectionRemovedDispatchOutcome.RETRY, buildDispatcher().dispatch { _, _ -> postCalls.incrementAndGet() })
        assertEquals(0, postCalls.get())
        assertTrue(store.pending?.sameEventAs(original) == true)

        // 3. SET with TEMPORARILY_UNAVAILABLE / TRANSITION_IN_PROGRESS / UNCLASSIFIED / PAIRING_REQUIRED or blank identity -> RETRY, 0 HTTP.
        currentPinStatus.set(ParentPinStatus.SET)
        for (nonS1 in listOf(
            PairingLifecycleState.TEMPORARILY_UNAVAILABLE,
            PairingLifecycleState.TRANSITION_IN_PROGRESS,
            PairingLifecycleState.UNCLASSIFIED,
            PairingLifecycleState.PAIRING_REQUIRED,
        )) {
            currentPairingState.set(nonS1)
            assertEquals("state=$nonS1 must RETRY", ProtectionRemovedDispatchOutcome.RETRY, buildDispatcher().dispatch { _, _ -> postCalls.incrementAndGet() })
            assertEquals(0, postCalls.get())
            assertTrue(store.pending?.sameEventAs(original) == true)
        }
        currentPairingState.set(PairingLifecycleState.PAIRED)
        // Still blank identity -> RETRY, 0 HTTP!
        assertEquals(ProtectionRemovedDispatchOutcome.RETRY, buildDispatcher().dispatch { _, _ -> postCalls.incrementAndGet() })
        assertEquals(0, postCalls.get())
        assertTrue(store.pending?.sameEventAs(original) == true)

        // 4. Recovery once: SET + S1 + exact (deviceId, enrollmentKey) + admin disabled -> SENT once; second run -> ALREADY_DONE.
        currentDeviceId.set("dev-1")
        currentEnrollmentKey.set("ek-1")
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, buildDispatcher().dispatch { _, _ -> postCalls.incrementAndGet() })
        assertEquals(1, postCalls.get())
        assertNull(store.pending)
        assertTrue(store.isEventDelivered("ek-1", original.eventId))

        // Re-inserting an already-delivered record clears it as ALREADY_DONE with 0 extra HTTP calls.
        store.setPending(original)
        assertEquals(ProtectionRemovedDispatchOutcome.ALREADY_DONE, buildDispatcher().dispatch { _, _ -> postCalls.incrementAndGet() })
        assertEquals(1, postCalls.get())
        assertNull(store.pending)

        // 5. All drop conditions (fresh distinct event):
        val fresh = PendingProtectionRemoved(atMs = original.atMs + 10_000L, enrollmentKey = "ek-1", deviceId = "dev-1")

        // 5a. CONFIRMED_ABSENT -> DROP_PIN_NOT_CONFIGURED (0 HTTP, cleared)
        store.setPending(fresh)
        currentPinStatus.set(ParentPinStatus.CONFIRMED_ABSENT)
        assertEquals(ProtectionRemovedDispatchOutcome.DROP_PIN_NOT_CONFIGURED, buildDispatcher().dispatch { _, _ -> postCalls.incrementAndGet() })
        assertNull(store.pending)

        // 5b. Confirmed S0 UNPAIRED (even if PIN is UNVERIFIABLE) -> DROP_NOT_PAIRED (0 HTTP, cleared)
        store.setPending(fresh)
        currentPinStatus.set(ParentPinStatus.UNVERIFIABLE)
        currentPairingState.set(PairingLifecycleState.UNPAIRED)
        assertEquals(ProtectionRemovedDispatchOutcome.DROP_NOT_PAIRED, buildDispatcher().dispatch { _, _ -> postCalls.incrementAndGet() })
        assertNull(store.pending)

        // 5c. Enrolment / family change (readable identity differs, even while UNVERIFIABLE) -> DROP_ENROLLMENT_MISMATCH (0 HTTP, cleared)
        store.setPending(fresh)
        currentPinStatus.set(ParentPinStatus.UNVERIFIABLE)
        currentPairingState.set(PairingLifecycleState.PAIRED)
        currentEnrollmentKey.set("ek-other-family")
        assertEquals(ProtectionRemovedDispatchOutcome.DROP_ENROLLMENT_MISMATCH, buildDispatcher().dispatch { _, _ -> postCalls.incrementAndGet() })
        assertNull(store.pending)

        // 5d. Admin restored: unconfirmed active holds; confirmed re-enable (observedInactive == true) drops (0 HTTP, cleared)
        store.setPending(fresh.copy(observedInactive = false))
        currentEnrollmentKey.set("ek-1")
        adminActive.set(true)
        assertEquals(ProtectionRemovedDispatchOutcome.HOLD_ADMIN_ACTIVE_UNCONFIRMED, buildDispatcher().dispatch { _, _ -> postCalls.incrementAndGet() })
        assertNotNull(store.pending)
        store.setPending(fresh.copy(observedInactive = true))
        assertEquals(ProtectionRemovedDispatchOutcome.DROP_ADMIN_REENABLED, buildDispatcher().dispatch { _, _ -> postCalls.incrementAndGet() })
        assertNull(store.pending)

        // 5e. Stale / malformed pending record -> ALREADY_DONE (0 HTTP, cleared)
        store.setPending(PendingProtectionRemoved(atMs = 0L, enrollmentKey = "ek-1", deviceId = "dev-1"))
        adminActive.set(false)
        assertEquals(ProtectionRemovedDispatchOutcome.ALREADY_DONE, buildDispatcher().dispatch { _, _ -> postCalls.incrementAndGet() })
        assertNull(store.pending)

        // 5f. Matching-record-only clear: if pending changed mid-dispatch to a newer record, clearPendingIfMatches does NOT wipe the newer one!
        val newer = PendingProtectionRemoved(atMs = fresh.atMs + 5_000L, enrollmentKey = "ek-2", deviceId = "dev-2")
        val racedStore = InMemoryProtectionRemovedStore(fresh, readCurrentEnrollmentKey = { "ek-1" })
        val racedDispatcher = ProtectionRemovedDispatcher(
            readPending = racedStore::readPending,
            clearPendingIfMatches = racedStore::clearPendingIfMatches,
            isEventDelivered = racedStore::isEventDelivered,
            isEventRejected = racedStore::isEventRejected,
            recordSentAndClearIfMatches = { racedStore.recordSentAndClearIfMatches(it) },
            recordRejectedAndClearIfMatches = { racedStore.recordRejectedAndClearIfMatches(it) },
            markObservedInactiveIfMatches = racedStore::markObservedInactiveIfMatches,
            isPaired = { false },
            readDeviceId = { "dev-1" },
            readEnrollmentKey = { "ek-1" },
            isAdminActive = { false },
            readPinStatus = {
                // Simulate concurrent newer record replacing `fresh` before drop runs
                racedStore.setPending(newer)
                ParentPinStatus.CONFIRMED_ABSENT
            },
            readPairingState = { PairingLifecycleState.PAIRED },
        )
        assertEquals(ProtectionRemovedDispatchOutcome.DROP_PIN_NOT_CONFIGURED, racedDispatcher.dispatch { _, _ -> postCalls.incrementAndGet() })
        assertEquals("newer pending record must NOT be cleared by stale drop", newer, racedStore.pending)
        assertEquals("zero spurious HTTP calls across all drop/retry cases", 1, postCalls.get())

        // 6. Worker source uses single snapshot (0 second pinStore.isConfigured() read)
        val workerSrc = File(locateAppDir(), "src/main/java/com/familyshield/agent/security/ProtectionRemovedWorker.kt").readText()
        assertFalse(workerSrc.contains("pinStore.isConfigured()"))
        assertTrue(workerSrc.contains("readPinStatus = { pinStatus }"))
        assertTrue(workerSrc.contains("readPairingState = { decision.state }"))
    }

    @Test
    fun `N2 - GuardianAdminOnDisabledCoordinator queues bound notice without sending on UNVERIFIABLE and delivers only on SET+S1 or drops on CONFIRMED_ABSENT`() = runBlocking {
        val pending = AtomicReference<PendingProtectionRemoved?>(null)
        val pinVerifiedFlag = AtomicBoolean(true)
        val sendNowCalls = AtomicInteger(0)
        val consumeCalls = AtomicInteger(0)

        // 1. UNVERIFIABLE with pinVerified=true and valid identity -> ENQUEUE_FOR_RETRY_ONLY (0 immediate send, flag consumed once!)
        val actionUnverifiable = GuardianAdminOnDisabledCoordinator.handleSanctionedRemoval(
            outcome = AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL,
            removedAtMs = 1_765_100_000_000L,
            consumePinVerified = { consumeCalls.incrementAndGet(); pinVerifiedFlag.getAndSet(false) },
            readDeviceId = { "dev-n2" },
            readEnrollmentKey = { "ek-n2" },
            resolvePinStatus = { ParentPinStatus.UNVERIFIABLE },
            enqueue = { pending.set(it) },
            sendNow = { sendNowCalls.incrementAndGet() },
        )
        assertEquals(ProtectionRemovedPolicy.OnDisabledAction.ENQUEUE_FOR_RETRY_ONLY, actionUnverifiable)
        assertEquals(1, consumeCalls.get())
        assertFalse("sanctioned pinVerified flag must be consumed once", pinVerifiedFlag.get())
        assertEquals(0, sendNowCalls.get())
        assertNotNull(pending.get())
        assertEquals("dev-n2", pending.get()!!.deviceId)
        assertEquals("ek-n2", pending.get()!!.enrollmentKey)

        // Re-running onDisabled after flag consumption does nothing (condition a).
        val secondAction = GuardianAdminOnDisabledCoordinator.handleSanctionedRemoval(
            outcome = AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL,
            removedAtMs = 1_765_100_005_000L,
            consumePinVerified = { pinVerifiedFlag.getAndSet(false) },
            readDeviceId = { "dev-n2" },
            readEnrollmentKey = { "ek-n2" },
            resolvePinStatus = { ParentPinStatus.SET },
            enqueue = { error("must not enqueue after flag consumed") },
            sendNow = { error("must not send after flag consumed") },
        )
        assertEquals(ProtectionRemovedPolicy.OnDisabledAction.DO_NOTHING, secondAction)

        // Condition (b): queued notice stays RETRY while UNVERIFIABLE, then delivers ONCE on SET + S1 + same identity + admin disabled.
        val httpPosts = AtomicInteger(0)
        val n2Store = InMemoryProtectionRemovedStore(
            initialPending = pending.get(),
            readCurrentEnrollmentKey = { "ek-n2" },
        )
        val statusRef = AtomicReference(ParentPinStatus.UNVERIFIABLE)
        val dispatcher = ProtectionRemovedDispatcher(
            readPending = n2Store::readPending,
            clearPendingIfMatches = n2Store::clearPendingIfMatches,
            isEventDelivered = n2Store::isEventDelivered,
            isEventRejected = n2Store::isEventRejected,
            recordSentAndClearIfMatches = { n2Store.recordSentAndClearIfMatches(it) },
            recordRejectedAndClearIfMatches = { n2Store.recordRejectedAndClearIfMatches(it) },
            markObservedInactiveIfMatches = n2Store::markObservedInactiveIfMatches,
            isPaired = { true },
            readDeviceId = { "dev-n2" },
            readEnrollmentKey = { "ek-n2" },
            isAdminActive = { false },
            readPinStatus = { statusRef.get() },
            readPairingState = { PairingLifecycleState.PAIRED },
        )
        assertEquals(ProtectionRemovedDispatchOutcome.RETRY, dispatcher.dispatch { _, _ -> httpPosts.incrementAndGet() })
        assertEquals(0, httpPosts.get())
        statusRef.set(ParentPinStatus.SET)
        assertEquals(ProtectionRemovedDispatchOutcome.SENT, dispatcher.dispatch { _, _ -> httpPosts.incrementAndGet() })
        assertEquals(1, httpPosts.get())
        assertNull(n2Store.pending)

        // Condition (c): notice queued while UNVERIFIABLE is DROPPED (0 HTTP) if status later resolves CONFIRMED_ABSENT!
        pinVerifiedFlag.set(true)
        assertEquals(
            ProtectionRemovedPolicy.OnDisabledAction.ENQUEUE_FOR_RETRY_ONLY,
            GuardianAdminOnDisabledCoordinator.handleSanctionedRemoval(
                outcome = AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL,
                removedAtMs = 1_765_200_000_000L,
                consumePinVerified = { pinVerifiedFlag.getAndSet(false) },
                readDeviceId = { "dev-n2" },
                readEnrollmentKey = { "ek-n2" },
                resolvePinStatus = { ParentPinStatus.UNVERIFIABLE },
                enqueue = { n2Store.setPending(it) },
                sendNow = { sendNowCalls.incrementAndGet() },
            ),
        )
        assertNotNull(n2Store.pending)
        statusRef.set(ParentPinStatus.CONFIRMED_ABSENT)
        assertEquals(ProtectionRemovedDispatchOutcome.DROP_PIN_NOT_CONFIGURED, dispatcher.dispatch { _, _ -> httpPosts.incrementAndGet() })
        assertEquals("confirmed absent must drop without sending", 1, httpPosts.get())
        assertNull(n2Store.pending)

        // Blank identity refuses to enqueue any unbound notice.
        pinVerifiedFlag.set(true)
        assertEquals(
            ProtectionRemovedPolicy.OnDisabledAction.DO_NOTHING,
            GuardianAdminOnDisabledCoordinator.handleSanctionedRemoval(
                outcome = AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL,
                removedAtMs = 1_765_300_000_000L,
                consumePinVerified = { pinVerifiedFlag.getAndSet(false) },
                readDeviceId = { "" },
                readEnrollmentKey = { "ek-n2" },
                resolvePinStatus = { ParentPinStatus.UNVERIFIABLE },
                enqueue = { error("must never queue unbound notice") },
                sendNow = { error("must never send unbound notice") },
            ),
        )

        // SET + pinVerified -> ENQUEUE_AND_SEND_NOW.
        pinVerifiedFlag.set(true)
        assertEquals(
            ProtectionRemovedPolicy.OnDisabledAction.ENQUEUE_AND_SEND_NOW,
            GuardianAdminOnDisabledCoordinator.handleSanctionedRemoval(
                outcome = AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL,
                removedAtMs = 1_765_400_000_000L,
                consumePinVerified = { pinVerifiedFlag.getAndSet(false) },
                readDeviceId = { "dev-n2" },
                readEnrollmentKey = { "ek-n2" },
                resolvePinStatus = { ParentPinStatus.SET },
                enqueue = { pending.set(it) },
                sendNow = { sendNowCalls.incrementAndGet() },
            ),
        )
        assertEquals(1, sendNowCalls.get())
    }

    // ------------------------------------------------------------------------
    // N3: Monotonic 60-second per-identity cooldown ONLY for failed repair writes
    // ------------------------------------------------------------------------

    @Test
    fun `N3 - failed marker repair uses monotonic 60s per-identity cooldown without caching status or deferring new identity, set(), or restart`() {
        val prefs = FakePrefs(mutableMapOf(SecureStore.KEY_PARENT_PIN to ParentPin.hash("4829")))
        val marker = InMemoryParentPinMarkerStore(initialPresent = false, failCommits = true)
        val clockMs = AtomicLong(10_000L)
        val pinStore = ParentPinStore(
            secureStore = buildSecureStore(prefs),
            markerStore = marker,
            hasSetupCompleted = { false },
            elapsedMsClock = { clockMs.get() },
        )

        // 1. First failed repair attempt on dev-A runs immediately; status is SET.
        assertEquals(ParentPinStatus.SET, pinStore.resolveStatus("dev-A", setupCompletedOnce = true))
        assertEquals(1, marker.commitCalls)

        // 2. Inside 60s cooldown (t = +59_999 ms): repair is skipped (commitCalls stays 1), status STILL SET.
        clockMs.set(10_000L + ParentPinStore.FAILED_MARKER_REPAIR_COOLDOWN_MS - 1L)
        assertEquals(ParentPinStatus.SET, pinStore.resolveStatus("dev-A", setupCompletedOnce = true))
        assertEquals(1, marker.commitCalls)

        // 3. Status is NEVER cached: if store flips unreadable inside cooldown, resolveStatus IMMEDIATELY returns UNVERIFIABLE!
        prefs.unavailable.set(true)
        assertEquals(ParentPinStatus.UNVERIFIABLE, pinStore.resolveStatus("dev-A", setupCompletedOnce = true))
        prefs.unavailable.set(false)
        assertTrue(pinStore.reopenIfUnreadable())

        // 4. Different identity dev-B inside dev-A's cooldown attempts its first repair IMMEDIATELY!
        assertEquals(ParentPinStatus.SET, pinStore.resolveStatus("dev-B", setupCompletedOnce = true))
        assertEquals(2, marker.commitCalls)

        // 5. After 60s elapsed on dev-A, repair retries; once commits succeed, marker is persisted and cooldown clears.
        clockMs.set(10_000L + ParentPinStore.FAILED_MARKER_REPAIR_COOLDOWN_MS)
        marker.failCommits = false
        assertEquals(ParentPinStatus.SET, pinStore.resolveStatus("dev-A", setupCompletedOnce = true))
        assertEquals(3, marker.commitCalls)
        assertTrue(marker.readMarker().present)
        assertEquals("dev-A", marker.readMarker().deviceId)

        // 6. set() is NEVER deferred by cooldown, and if set()'s marker write fails, the very first resolveStatus repair runs immediately!
        marker.clearCommitted()
        marker.failCommits = true
        val callsBeforeSet = marker.commitCalls
        assertTrue(pinStore.set("5931", deviceId = "dev-A"))
        assertEquals("set() must attempt marker commit immediately", callsBeforeSet + 1, marker.commitCalls)
        assertEquals(ParentPinStatus.SET, pinStore.resolveStatus("dev-A", setupCompletedOnce = true))
        assertEquals("first repair after failed set() must run immediately", callsBeforeSet + 2, marker.commitCalls)

        // 7. Process restart (fresh ParentPinStore instance) attempts first repair immediately!
        val restartedStore = ParentPinStore(
            secureStore = buildSecureStore(prefs),
            markerStore = marker,
            hasSetupCompleted = { false },
            elapsedMsClock = { clockMs.get() }, // same timestamp!
        )
        assertEquals(ParentPinStatus.SET, restartedStore.resolveStatus("dev-A", setupCompletedOnce = true))
        assertEquals("first repair after restart must run immediately", callsBeforeSet + 3, marker.commitCalls)
    }

    // ------------------------------------------------------------------------
    // 7-locale wording, ScrollView, RTL direction, and :888 / :1656 wiring
    // ------------------------------------------------------------------------

    @Test
    fun `7-locale strings, ScrollView, RTL TEXT_DIRECTION_LOCALE, and single-snapshot line 888 are wired cleanly`() {
        val appDir = locateAppDir()
        val locales = listOf("values", "values-ar", "values-fr", "values-in", "values-ms", "values-tr", "values-ur")
        val requiredKeys = listOf(
            "pin_gate_unverifiable_title",
            "pin_gate_unverifiable_message",
            "setup_retry_temporarily_unavailable",
            "pair_network_error",
        )
        val dbf = DocumentBuilderFactory.newInstance()
        for (locale in locales) {
            val xmlFile = File(appDir, "src/main/res/$locale/strings.xml")
            assertTrue("missing $locale/strings.xml", xmlFile.isFile)
            val doc = dbf.newDocumentBuilder().parse(xmlFile)
            val nodes = doc.getElementsByTagName("string")
            val map = mutableMapOf<String, String>()
            for (i in 0 until nodes.length) {
                val el = nodes.item(i)
                val name = el.attributes?.getNamedItem("name")?.nodeValue ?: continue
                map[name] = el.textContent ?: ""
            }
            for (key in requiredKeys) {
                assertTrue("$locale missing $key", !map[key].isNullOrBlank())
            }
            // No connectivity attribution in the 3 new strings.
            for (key in requiredKeys.take(3)) {
                val v = map[key]!!.lowercase()
                assertFalse("$locale/$key must not attribute to wifi/network", v.contains("wi-fi") || v.contains("wifi") || v.contains("network error"))
            }
        }

        val gateSrc = File(appDir, "src/main/java/com/familyshield/agent/security/TamperGuardActivity.kt").readText()
        assertTrue(gateSrc.contains("ScrollView(this)"))
        assertTrue(gateSrc.contains("View.TEXT_DIRECTION_LOCALE"))
        assertTrue(gateSrc.contains("R.string.pin_gate_unverifiable_title"))
        assertTrue(gateSrc.contains("R.string.pin_gate_unverifiable_message"))
        assertTrue(gateSrc.contains("reasonView.visibility = if (unverifiable) View.GONE else View.VISIBLE"))
        assertFalse("TamperGuardActivity must not show pair_network_error", gateSrc.contains("R.string.pair_network_error"))

        val pairingSrc = File(appDir, "src/main/java/com/familyshield/agent/setup/PairingActivity.kt").readText()
        val retryFn = pairingSrc.substringAfter("private fun showTemporarilyUnavailableRetry()").substringBefore("private fun showForm(")
        assertTrue(retryFn.contains("R.string.setup_retry_temporarily_unavailable"))
        assertTrue(retryFn.contains("View.TEXT_DIRECTION_LOCALE"))
        assertFalse("showTemporarilyUnavailableRetry must not show pair_network_error", retryFn.contains("R.string.pair_network_error"))
        assertTrue("genuine network error path keeps pair_network_error", pairingSrc.contains("R.string.pair_network_error"))
        assertTrue("onResume and permission return reuse resolved pinStatus snapshot", pairingSrc.contains("parentSettingsOnDisplay(pinStatus)"))
        assertTrue("A21 dataClearedDetected keeps pinStore.isConfigured() untouched", pairingSrc.contains("pinConfigured = pinStore.isConfigured()"))
    }

    @Test
    fun `retry screen and PIN gate preserve scrollable emergency reachability and non-compounding insets`() {
        val appDir = locateAppDir()
        val pairingSrc = File(appDir, "src/main/java/com/familyshield/agent/setup/PairingActivity.kt").readText()
        val retryFn = pairingSrc.substringAfter("private fun showTemporarilyUnavailableRetry()").substringBefore("private fun showForm(")

        // retry screen must scroll at 320 dp / 200% so
        // Try again, Call a parent, Emergency call, and c02_emergency_note stay reachable.
        assertTrue("showTemporarilyUnavailableRetry must wrap content in ScrollView", retryFn.contains("ScrollView("))
        assertTrue("showTemporarilyUnavailableRetry ScrollView must set isFillViewport = true", retryFn.contains("isFillViewport = true"))
        assertTrue("showTemporarilyUnavailableRetry must re-apply idempotent root insets", retryFn.contains("ViewCompat.requestApplyInsets(root)"))
        assertTrue("showTemporarilyUnavailableRetry must preserve emergency call action", retryFn.contains("R.string.lock_emergency_call") && retryFn.contains("openDialer()"))
        assertTrue("showTemporarilyUnavailableRetry must preserve call parent action", retryFn.contains("R.string.c01_call_parent") && retryFn.contains("openParentDialer()"))
        assertTrue("showTemporarilyUnavailableRetry must preserve retry action", retryFn.contains("R.string.sos_retry"))
        assertEquals(
            "all 3 labels on retry screen must set TEXT_DIRECTION_LOCALE",
            3,
            Regex("""View\.TEXT_DIRECTION_LOCALE""").findAll(retryFn).count(),
        )

        // Repeated insets on constant base padding must be idempotent (never compound).
        val basePad = 48
        val firstPass = com.familyshield.agent.setup.SystemBarPadding.of(basePad, 0, 96, 0, 64)
        val secondPass = com.familyshield.agent.setup.SystemBarPadding.of(basePad, 0, 96, 0, 64)
        assertEquals("repeated insets with fixed basePad must not compound", firstPass, secondPass)
        assertEquals(basePad + 96, firstPass.top)
        assertEquals(basePad + 64, firstPass.bottom)

        // TamperGuardActivity: bounded dp padding + non-compounding SystemBarPadding insets + onCreate UNVERIFIABLE guard.
        val gateSrc = File(appDir, "src/main/java/com/familyshield/agent/security/TamperGuardActivity.kt").readText()
        assertTrue("TamperGuardActivity must apply SystemBarPadding via OnApplyWindowInsetsListener", gateSrc.contains("setOnApplyWindowInsetsListener") && gateSrc.contains("SystemBarPadding.of("))
        assertFalse("TamperGuardActivity must not compound padding from existing view.paddingTop", gateSrc.contains("paddingTop +"))
        assertTrue("TamperGuardActivity onCreate must guard lockout banner when UNVERIFIABLE", gateSrc.contains("gatePinStatus != ParentPinStatus.UNVERIFIABLE && PinLockout.isLocked("))
    }
}
