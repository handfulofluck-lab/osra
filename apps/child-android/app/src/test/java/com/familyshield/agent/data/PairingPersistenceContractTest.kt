package com.familyshield.agent.data

import android.content.Context
import android.content.SharedPreferences
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.preferencesOf
import androidx.datastore.preferences.core.stringPreferencesKey
import com.familyshield.agent.security.AdminDisabledOutcome
import com.familyshield.agent.security.GuardianAdminOnDisabledCoordinator
import com.familyshield.agent.security.InMemoryProtectionRemovedStore
import com.familyshield.agent.security.ParentPinStatus
import com.familyshield.agent.security.PendingProtectionRemoved
import com.familyshield.agent.security.PinAttemptStorage
import com.familyshield.agent.security.PinAttemptStore
import com.familyshield.agent.security.ProtectionRemovedDispatcher
import com.familyshield.agent.security.SecureStore
import com.familyshield.agent.security.SecureStoreOpener
import com.familyshield.agent.security.SecureStoreWriter
import com.familyshield.agent.setup.ManagedDecision
import com.familyshield.agent.setup.PairingClassifier
import com.familyshield.agent.setup.PairingLifecycleState
import com.familyshield.agent.setup.PairingSeal
import com.familyshield.agent.setup.ScanScopeDecision
import com.familyshield.agent.setup.SettlementAction
import java.io.IOException
import java.util.Collections
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * Piece 2: behavioral recording-double, SplitDisk 3-state
 * SecureStore, mutex/Row-C concurrency, S4 settlement, A19a-d, and clearPairing() tests.
 */
class PairingPersistenceContractTest {

    private class SplitDisk(
        val durable: MutableMap<String, String> = Collections.synchronizedMap(mutableMapOf()),
        val diskWorks: AtomicBoolean = AtomicBoolean(true),
        val failClosedUnreadable: AtomicBoolean = AtomicBoolean(false),
    )

    private class InMemoryPrefs(
        private val backing: MutableMap<String, Any?> = Collections.synchronizedMap(mutableMapOf()),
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
                if (cleared) backing.clear()
                pending.forEach { (k, v) -> if (v == null) backing.remove(k) else backing[k] = v }
                return true
            }
            override fun apply() {
                commit()
            }
        }
    }

    private fun openSplitSecureStore(disk: SplitDisk): SecureStore {
        val volatileCopy: MutableMap<String, String> = Collections.synchronizedMap(HashMap(disk.durable))
        val noop = com.familyshield.agent.security.NoopSharedPreferences()
        val encPrefs = object : SharedPreferences by InMemoryPrefs(mutableMapOf()) {
            private val inner = InMemoryPrefs(volatileCopy as MutableMap<String, Any?>)
            override fun getAll(): MutableMap<String, *> = inner.getAll()
            override fun getString(key: String?, defValue: String?): String? = inner.getString(key, defValue)
            override fun contains(key: String?): Boolean = inner.contains(key)
            override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
                private val staged = mutableMapOf<String, String?>()
                private var cleared = false
                override fun putString(key: String?, value: String?) = apply { if (key != null) staged[key] = value }
                override fun putStringSet(key: String?, values: MutableSet<String>?) = this
                override fun putInt(key: String?, value: Int) = this
                override fun putLong(key: String?, value: Long) = this
                override fun putFloat(key: String?, value: Float) = this
                override fun putBoolean(key: String?, value: Boolean) = this
                override fun remove(key: String?) = apply { if (key != null) staged[key] = null }
                override fun clear() = apply { cleared = true }
                private fun land(isCommit: Boolean): Boolean {
                    if (disk.failClosedUnreadable.get()) {
                        throw IllegalStateException("Keystore fail-closed mid-session (A19b)")
                    }
                    if (cleared) volatileCopy.clear()
                    staged.forEach { (k, v) -> if (v == null) volatileCopy.remove(k) else volatileCopy[k] = v }
                    if (!disk.diskWorks.get()) return false
                    synchronized(disk.durable) {
                        disk.durable.clear()
                        disk.durable.putAll(volatileCopy)
                    }
                    return true
                }
                override fun commit(): Boolean = land(isCommit = true)
                override fun apply() { land(isCommit = false) }
            }
        }
        val plainPrefs = InMemoryPrefs()
        return SecureStore {
            if (disk.failClosedUnreadable.get()) {
                SecureStoreOpener(
                    openEncrypted = { throw IllegalStateException("Keystore broken") },
                    openPlain = { plainPrefs },
                    empty = { noop },
                    deleteFile = {},
                    entries = { s -> s.all.filterValues { it is String }.mapValues { it.value as String } },
                    contains = { s, k -> s.contains(k) },
                    putAll = { s, vals -> s.edit().apply { vals.forEach { (k, v) -> putString(k, v) } }.commit() },
                    log = { _, _ -> },
                )
            } else {
                SecureStoreOpener(
                    openEncrypted = { encPrefs },
                    openPlain = { plainPrefs },
                    empty = { noop },
                    deleteFile = {},
                    entries = { s -> s.all.filterValues { it is String }.mapValues { it.value as String } },
                    contains = { s, k -> s.contains(k) },
                    putAll = { s, vals -> s.edit().apply { vals.forEach { (k, v) -> putString(k, v) } }.commit() },
                    log = { _, _ -> },
                )
            }
        }
    }

    data class RecordedEdit(
        val changedKeys: Set<String>,
        val removedKeys: Set<String>,
        val beforeSnapshot: Map<String, Any?>,
        val afterSnapshot: Map<String, Any?>,
    )

    private class RecordingDataStore(initial: Preferences = emptyPreferences()) : DataStore<Preferences> {
        val state = MutableStateFlow(initial)
        val edits = mutableListOf<RecordedEdit>()
        var failReads = false
        var failNextUpdate = false
        val updateFailures = AtomicInteger(0)
        var failAfterUpdatesCount: Int? = null
        private var successfulUpdates = 0

        override val data: Flow<Preferences> = state.map {
            if (failReads) throw IOException("DataStore read error")
            it
        }

        override suspend fun updateData(transform: suspend (t: Preferences) -> Preferences): Preferences {
            if (failReads) throw IOException("DataStore read error")
            val failCount = failAfterUpdatesCount
            if (failNextUpdate || (failCount != null && successfulUpdates >= failCount)) {
                failNextUpdate = false
                updateFailures.incrementAndGet()
                throw IOException("DataStore write failed")
            }
            val before = state.value
            val beforeMap = before.asMap().entries.associate { it.key.name to it.value }
            val after = transform(before)
            val afterMap = after.asMap().entries.associate { it.key.name to it.value }
            val allKeys = beforeMap.keys + afterMap.keys
            val changed = allKeys.filter { beforeMap[it] != afterMap[it] && afterMap.containsKey(it) }.toSet()
            val removed = allKeys.filter { beforeMap.containsKey(it) && !afterMap.containsKey(it) }.toSet()
            edits += RecordedEdit(changed, removed, beforeMap, afterMap)
            successfulUpdates += 1
            state.value = after
            return after
        }
    }

    private fun newSettings(
        disk: SplitDisk,
        dataStore: DataStore<Preferences>,
        seq: AtomicInteger = AtomicInteger(0),
    ): AgentSettings {
        val ctx = Mockito.mock(Context::class.java)
        val pinMap = mutableMapOf<String, String?>()
        val pinStore = PinAttemptStore(object : PinAttemptStorage {
            override fun get(key: String): String? = pinMap[key]
            override fun put(key: String, value: String?) {
                if (value == null) pinMap.remove(key) else pinMap[key] = value
            }
        })
        return AgentSettings(
            context = ctx,
            secure = openSplitSecureStore(disk),
            pinAttempts = pinStore,
            store = dataStore,
            markUpgradeMigrated = {},
            testAfterClearHook = {},
            testAfterSaveHook = {},
            uuidGenerator = { "uuid-${seq.incrementAndGet()}" },
        )
    }

    private val unlinkMark = booleanPreferencesKey("unlink_pending")

    @Test
    fun `a new pairing starts without the mark of an earlier removal`() = runBlocking {
        val disk = SplitDisk()
        val ds = RecordingDataStore()
        val settings = newSettings(disk, ds)
        settings.setUnlinkPending(true)
        assertTrue(settings.savePairing("https://example.test", "jwt-B", "dev-B", "child-B", "hmac-B"))

        assertFalse("services and previews may start", settings.unlinkPendingSync())
        assertNull(ds.state.value[unlinkMark])
        assertFalse("a restart does not remove the new pairing", newSettings(disk, ds).unlinkPending())
    }

    @Test
    fun `a mark that an older version left on a paired phone is dropped at the next start`() = runBlocking {
        val disk = SplitDisk()
        val ds = RecordingDataStore()
        assertTrue(newSettings(disk, ds).savePairing("https://example.test", "jwt-B", "dev-B", "child-B", "hmac-B"))
        ds.updateData { it.toMutablePreferences().apply { set(unlinkMark, true) } }

        assertFalse("whoever reads it first", newSettings(disk, ds).unlinkPendingSync())
        assertFalse(newSettings(disk, ds).unlinkPending())
        assertNull(ds.state.value[unlinkMark])
        assertEquals("dev-B", newSettings(disk, ds).deviceId())
    }

    @Test
    fun `an unfinished removal without a pairing is still finished at the next start`() = runBlocking {
        val disk = SplitDisk()
        val ds = RecordingDataStore()
        newSettings(disk, ds).setUnlinkPending(true)
        assertTrue(newSettings(disk, ds).unlinkPending())
        assertEquals(true, ds.state.value[unlinkMark])
    }

    @Test
    fun `a removal that is running holds everything back while the device id is still there`() = runBlocking {
        val settings = newSettings(SplitDisk(), RecordingDataStore())
        assertTrue(settings.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
        settings.setUnlinkPending(true)
        assertTrue(settings.unlinkPendingSync())
        assertTrue(settings.unlinkPending())
    }

    @Test
    fun `failed pending writes leave the in-memory mark matching the durable one`() = runBlocking {
        val ds = RecordingDataStore()
        val settings = newSettings(SplitDisk(), ds)
        ds.failNextUpdate = true
        assertNotNull(runCatching { settings.setUnlinkPending(true) }.exceptionOrNull())
        // Mutant: caching pending before store.edit leaves true here and disables protection in-process.
        assertFalse(settings.unlinkPendingSync())

        settings.setUnlinkPending(true)
        assertTrue(settings.unlinkPendingSync())
        ds.failNextUpdate = true
        assertNotNull(runCatching { settings.finishUnlink() }.exceptionOrNull())
        assertTrue("a failed clear cannot claim the durable mark is gone", settings.unlinkPendingSync())
    }

    @Test
    fun `3-state A19b SecureStoreWriter catches commit=true when fail-closed NoopSharedPreferences flags unreadable`() {
        var isUnreadable = false
        val droppedValues = mutableMapOf<String, String>()
        val writer = SecureStoreWriter(
            unreadable = { isUnreadable },
            putString = { _, _ -> },
            getString = { droppedValues[it] },
            putPairingEntries = { _ ->
                // Simulate Keystore failing during commit: commit() returns true (Noop), unreadable flips true!
                isUnreadable = true
                true
            },
        )
        assertFalse(writer.writePairing("device_token", "jwt-new", "hmac_secret", "hmac-new"))
    }

    @Test
    fun `recording window through final commit permits only transition flag before Step 4 and zero early credential deletions`() = runBlocking {
        val disk = SplitDisk()
        val ds = RecordingDataStore()
        val settings = newSettings(disk, ds)

        // Seed prior S3 (KEY_PAIRING_REQUIRED set while old credentials still exist in SecureStore) so Fault E4
        // (early SecureStore deletion before Step 3) is directly observed in credsBeforeStep3.
        assertTrue(settings.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
        ds.updateData { it.toMutablePreferences().apply { set(booleanPreferencesKey("pairing_required"), true) } }
        ds.edits.clear()

        val s3Restart = newSettings(disk, ds)
        assertEquals(PairingLifecycleState.PAIRING_REQUIRED, s3Restart.classifyPairingState().state)
        ds.edits.clear()

        // Capture snapshot mid-save BEFORE final commit runs
        var editsBeforeFinalCommit: List<RecordedEdit> = emptyList()
        var credsBeforeStep3: Map<String, String> = emptyMap()
        s3Restart.onBeforeCredentialWriteForTesting = {
            credsBeforeStep3 = HashMap(disk.durable)
        }
        s3Restart.onBeforeFinalCommitForTesting = {
            editsBeforeFinalCommit = ds.edits.toList()
        }

        val ok = s3Restart.savePairing("https://example.test", "jwt-B", "dev-B", "child-B", "hmac-B")
        assertTrue(ok)

        // Full window check (Claude 3.4 + E1/E4 mutants): only ONE DataStore edit before final commit, 1 key only, 0 removals,
        // and prior SecureStore entries were still intact up to Step 3!
        assertEquals("Exactly 1 pre-final DataStore edit permitted", 1, editsBeforeFinalCommit.size)
        val early = editsBeforeFinalCommit.single()
        assertEquals(setOf("pairing_transition_pending"), early.changedKeys)
        assertTrue("No key may be removed early", early.removedKeys.isEmpty())
        assertEquals("Prior credentials must still exist before Step 3 (kills E4)", "jwt-A", credsBeforeStep3["device_token"])
        assertEquals("Prior HMAC must still exist before Step 3 (kills E4)", "hmac-A", credsBeforeStep3["hmac_secret"])

        // Final commit wrote new identity/scope/seal and cleared pending+required atomically
        assertEquals(2, ds.edits.size)
        val finalEdit = ds.edits[1]
        assertEquals("dev-B", finalEdit.afterSnapshot["device_id"])
        assertEquals("child-B", finalEdit.afterSnapshot["child_id"])
        assertEquals("child-B:dev-B", finalEdit.afterSnapshot["scan_scope"])
        assertEquals(PairingSeal.FORMAT_V1, finalEdit.afterSnapshot["pairing_format"])
        assertNotNull(finalEdit.afterSnapshot["pairing_seal"])
        assertNull(finalEdit.afterSnapshot["pairing_transition_pending"])
    }

    @Test
    fun `C8 refuses savePairing at entry on S1 and S2 with zero writes to either store`() = runBlocking {
        val disk = SplitDisk()
        val ds = RecordingDataStore()
        val s1Settings = newSettings(disk, ds)
        assertTrue(s1Settings.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
        ds.edits.clear()

        // C8 on S1: refused, zero writes
        assertFalse(s1Settings.savePairing("https://example.test", "jwt-B", "dev-B", "child-B", "hmac-B"))
        assertTrue(ds.edits.isEmpty())
        assertEquals("jwt-A", disk.durable["device_token"])

        // C8 on S2 (A19a unreadable store): refused, zero writes
        disk.failClosedUnreadable.set(true)
        val s2Settings = newSettings(disk, ds)
        assertFalse(s2Settings.savePairing("https://example.test", "jwt-B", "dev-B", "child-B", "hmac-B"))
        assertTrue(ds.edits.isEmpty())
        assertEquals("jwt-A", disk.durable["device_token"])
    }

    @Test
    fun `failed Step 3 keeps only the flag in window and settles S0 vs S3 cleanly with zero signed auth`() = runBlocking {
        // 1. S0 interrupted at Step 3 (A19b fail-closed store) -> S2 until recovery -> S0 after recovery, 0 signed auth
        val disk0 = SplitDisk()
        val ds0 = RecordingDataStore()
        val s0 = newSettings(disk0, ds0)
        s0.onBeforeCredentialWriteForTesting = {
            disk0.failClosedUnreadable.set(true)
        }
        assertFalse(s0.savePairing("https://example.test", "jwt-1", "dev-1", "child-1", "hmac-1"))
        assertEquals("Only the single transition flag changed on failed Step 3", 1, ds0.edits.size)
        assertEquals(setOf("pairing_transition_pending"), ds0.edits.single().changedKeys)
        assertEquals(PairingLifecycleState.TEMPORARILY_UNAVAILABLE, s0.currentDecisionSnapshot().state)
        assertFalse(s0.isSignAndUploadAllowedSync())
        assertNull(s0.verifiedDeviceTokenSync())
        assertNull(s0.verifiedHmacSecretSync())

        // Recover store -> restart -> settles S0 (UNPAIRED, UNMANAGED)
        disk0.failClosedUnreadable.set(false)
        val s0Restart = newSettings(disk0, ds0)
        val d0 = s0Restart.classifyPairingState()
        assertEquals(PairingLifecycleState.UNPAIRED, d0.state)
        assertEquals(ManagedDecision.UNMANAGED, d0.managed)
        assertFalse(s0Restart.isSignAndUploadAllowedSync())
        assertNull(s0Restart.verifiedDeviceTokenSync())
        assertNull(s0Restart.verifiedHmacSecretSync())

        // 2. Prior S3 interrupted at Step 4 (2nd write failed) -> cold restart settles S3 with 0 signed auth even with cred_B on disk!
        val disk3 = SplitDisk()
        val ds3 = RecordingDataStore()
        val setup = newSettings(disk3, ds3)
        assertTrue(setup.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
        disk3.durable.clear() // Lose creds on readable store -> enter S3
        val s3 = newSettings(disk3, ds3)
        assertEquals(PairingLifecycleState.PAIRING_REQUIRED, s3.classifyPairingState().state)
        ds3.edits.clear()
        s3.onBeforeFinalCommitForTesting = {
            ds3.failNextUpdate = true // Fail 2nd DataStore write AFTER cred_B landed!
        }
        assertFalse(s3.savePairing("https://example.test", "jwt-B", "dev-B", "child-B", "hmac-B"))
        assertEquals("jwt-B", disk3.durable["device_token"])
        assertEquals("Only transition flag changed on failed 2nd write", 1, ds3.edits.size)
        assertFalse(s3.isSignAndUploadAllowedSync())
        assertNull(s3.verifiedDeviceTokenSync())
        assertNull(s3.verifiedHmacSecretSync())

        // Cold restart + second restart -> settles to PAIRING_REQUIRED (S3) and stays idempotent
        val cold1 = newSettings(disk3, ds3)
        val dc1 = cold1.classifyPairingState()
        assertEquals(PairingLifecycleState.PAIRING_REQUIRED, dc1.state)
        assertEquals(ManagedDecision.MANAGED, dc1.managed)
        assertFalse(cold1.isSignAndUploadAllowedSync())
        assertNull(cold1.verifiedDeviceTokenSync())

        val cold2 = newSettings(disk3, ds3)
        val dc2 = cold2.classifyPairingState()
        assertEquals(PairingLifecycleState.PAIRING_REQUIRED, dc2.state)
        assertEquals(ManagedDecision.MANAGED, dc2.managed)
        assertNull(cold2.verifiedDeviceTokenSync())
    }

    @Test
    fun `lock mutant and Row C re-read keep concurrent classifier from settling during savePairing`() = runBlocking {
        val disk = SplitDisk()
        val ds = RecordingDataStore()
        val settings = newSettings(disk, ds)
        val pausedInSave = CompletableDeferred<Unit>()
        val resumeSave = CompletableDeferred<Unit>()

        settings.onBeforeCredentialWriteForTesting = {
            pausedInSave.complete(Unit)
            resumeSave.await()
        }

        val saveJob = launch(start = CoroutineStart.UNDISPATCHED) {
            settings.savePairing("https://example.test", "jwt-1", "dev-1", "child-1", "hmac-1")
        }
        pausedInSave.await()

        // Concurrent reader while transitionMutex is held MUST see TRANSITION_IN_PROGRESS with 0 writes
        val editsBeforeConcurrentRead = ds.edits.size
        val concurrentDecision = settings.classifyPairingState()
        assertEquals(PairingLifecycleState.TRANSITION_IN_PROGRESS, concurrentDecision.state)
        assertEquals(SettlementAction.NONE, concurrentDecision.settlementAction)
        assertFalse(concurrentDecision.canSignAndUpload)
        assertEquals(editsBeforeConcurrentRead, ds.edits.size)

        resumeSave.complete(Unit)
        saveJob.join()

        // Row C re-read after unlock MUST classify clean S1 without writing PAIRING_REQUIRED
        val postSaveEdits = ds.edits.size
        val postDecision = settings.classifyPairingState()
        assertEquals(PairingLifecycleState.PAIRED, postDecision.state)
        assertTrue(postDecision.canSignAndUpload)
        assertEquals(postSaveEdits, ds.edits.size)
    }

    @Test
    fun `clearPairing removes format, seal, scope, transition flag, and pairingRequired cleanly back to S0`() = runBlocking {
        val disk = SplitDisk()
        val ds = RecordingDataStore()
        val settings = newSettings(disk, ds)
        assertTrue(settings.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
        assertEquals(PairingLifecycleState.PAIRED, settings.classifyPairingState().state)

        settings.clearPairing()
        val prefs = ds.state.value.asMap().keys.map { it.name }.toSet()
        assertFalse(prefs.contains("scan_scope"))
        assertFalse(prefs.contains("pairing_format"))
        assertFalse(prefs.contains("pairing_seal"))
        assertFalse(prefs.contains("pairing_transition_pending"))
        assertFalse(prefs.contains("pairing_required"))
        assertEquals(PairingLifecycleState.UNPAIRED, settings.classifyPairingState().state)
        assertEquals(ManagedDecision.UNMANAGED, settings.currentDecisionSnapshot().managed)
        assertEquals(ScanScopeDecision.Unpaired, settings.currentDecisionSnapshot().scanScopeDecision)
    }

    @Test
    fun `orphan credential on S0 after settlement emits zero signed auth tokens`() = runBlocking {
        val disk = SplitDisk()
        val ds = RecordingDataStore()
        val settings = newSettings(disk, ds)
        settings.onBeforeFinalCommitForTesting = { ds.failNextUpdate = true }
        assertFalse(settings.savePairing("https://example.test", "jwt-orphan", "dev-1", "child-1", "hmac-orphan"))
        assertEquals("jwt-orphan", disk.durable["device_token"])

        val cold = newSettings(disk, ds)
        val decision = cold.classifyPairingState()
        assertEquals(PairingLifecycleState.UNPAIRED, decision.state)
        assertFalse(cold.isSignAndUploadAllowedSync())
        assertNull(cold.verifiedDeviceTokenSync())
        assertNull(cold.verifiedHmacSecretSync())
    }

    @Test
    fun `caller wiring Mutant 3 keeps PairingActivity submit-to-savePairing free of early writes or purges`() {
        var dir: java.io.File? = java.io.File(System.getProperty("user.dir") ?: ".").absoluteFile
        var pairingFile: java.io.File? = null
        while (dir != null) {
            val candidate = java.io.File(dir, "app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
            if (candidate.isFile) {
                pairingFile = candidate
                break
            }
            dir = dir.parentFile
        }
        val text = pairingFile!!.readText()
        assertTrue(text.indexOf("pairing = claim(serverUrl, code, name)") in 0 until text.indexOf("settings.savePairing("))
        val submitBlock = text.substringAfter("pairing = claim(serverUrl, code, name)")
            .substringBefore("settings.savePairing(")
        assertFalse("submit path must not write pairing keys before savePairing", submitBlock.contains("store.edit"))
        assertFalse("submit path must not clear pairing before savePairing", submitBlock.contains("clearPairing"))
        assertFalse("submit path must not purge scans before savePairing", submitBlock.contains("clearPending"))
        assertFalse("submit path must not set transition pending before savePairing", submitBlock.contains("TRANSITION_PENDING"))
    }

    @Test
    fun `R12 option i P4 runtime retry never deletes or migrates and requires read plus seal for recovery`() = runBlocking {
        val backing = Collections.synchronizedMap(mutableMapOf<String, String>())
        val deleteCount = AtomicInteger(0)
        val migrationCount = AtomicInteger(0)
        val deletedFiles = Collections.synchronizedList(mutableListOf<String>())
        val openShouldThrow = AtomicBoolean(false)
        val readShouldThrow = AtomicBoolean(false)

        val livePrefs = object : SharedPreferences by InMemoryPrefs(backing as MutableMap<String, Any?>) {
            override fun getString(key: String?, defValue: String?): String? {
                if (readShouldThrow.get()) throw IllegalStateException("Keystore AEAD read failure")
                return backing[key] ?: defValue
            }
            override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
                private val staged = mutableMapOf<String, String?>()
                override fun putString(key: String?, value: String?) = apply { if (key != null) staged[key] = value }
                override fun putStringSet(key: String?, values: MutableSet<String>?) = this
                override fun putInt(key: String?, v: Int) = this
                override fun putLong(key: String?, v: Long) = this
                override fun putFloat(key: String?, v: Float) = this
                override fun putBoolean(key: String?, v: Boolean) = this
                override fun remove(key: String?) = apply { if (key != null) staged[key] = null }
                override fun clear() = apply { backing.clear() }
                override fun commit(): Boolean {
                    staged.forEach { (k, v) -> if (v == null) backing.remove(k) else backing[k] = v }
                    return true
                }
                override fun apply() { commit() }
            }
            override fun getAll(): MutableMap<String, *> = HashMap(backing)
            override fun contains(key: String?): Boolean = backing.containsKey(key)
        }

        val secure = SecureStore {
            SecureStoreOpener(
                openEncrypted = {
                    if (openShouldThrow.get()) throw IllegalStateException("Keystore unavailable")
                    livePrefs
                },
                openPlain = { InMemoryPrefs() },
                empty = { com.familyshield.agent.security.NoopSharedPreferences() },
                deleteFile = { deletedFiles += it; deleteCount.incrementAndGet() },
                entries = { s -> s.all.filterValues { it is String }.mapValues { it.value as String } },
                contains = { s, k -> s.contains(k) },
                putAll = { _, _ -> migrationCount.incrementAndGet() },
                log = { _, _ -> },
            )
        }
        val ds = RecordingDataStore()
        val pinMap = mutableMapOf<String, String?>()
        val settings = AgentSettings(
            context = Mockito.mock(Context::class.java),
            secure = secure,
            pinAttempts = PinAttemptStore(object : PinAttemptStorage {
                override fun get(key: String): String? = pinMap[key]
                override fun put(key: String, value: String?) { if (value == null) pinMap.remove(key) else pinMap[key] = value }
            }),
            store = ds,
            markUpgradeMigrated = {},
            testAfterClearHook = {},
            testAfterSaveHook = {},
            uuidGenerator = { "uuid-p4" },
        )

        // Pair into verified S1 first (initial open only ever cleans fallback file, never primary store).
        assertTrue(settings.savePairing("https://example.test", "jwt-p4", "dev-p4", "child-p4", "hmac-p4"))
        assertEquals(PairingLifecycleState.PAIRED, settings.classifyPairingState().state)
        assertFalse("Primary encrypted file must not be deleted", deletedFiles.contains("osra_secure_store"))
        val deletesAfterInitialOpen = deleteCount.get()

        // Simulate runtime read error + temporarily failing reopen across repeated classify & C8 save attempts.
        readShouldThrow.set(true)
        openShouldThrow.set(true)
        assertEquals(PairingLifecycleState.TEMPORARILY_UNAVAILABLE, settings.classifyPairingState().state)
        assertEquals(PairingLifecycleState.TEMPORARILY_UNAVAILABLE, settings.classifyPairingState().state)
        assertFalse(settings.savePairing("https://example.test", "jwt-new", "dev-new", "child-new", "hmac-new"))
        assertEquals("Runtime retry must never delete any store file", deletesAfterInitialOpen, deleteCount.get())
        assertEquals("Runtime retry must never run migration/reset", 0, migrationCount.get())

        // Open succeeds alone, yet read STILL throws -> stays TEMPORARILY_UNAVAILABLE (S2), 0 new deletes.
        openShouldThrow.set(false)
        assertEquals(PairingLifecycleState.TEMPORARILY_UNAVAILABLE, settings.classifyPairingState().state)
        assertFalse(settings.isSignAndUploadAllowedSync())
        assertNull(settings.verifiedDeviceTokenSync())
        assertEquals(deletesAfterInitialOpen, deleteCount.get())

        // Genuine read + seal recovery -> restores S1 without clearing credentials or files.
        readShouldThrow.set(false)
        val recovered = settings.classifyPairingState()
        assertEquals(PairingLifecycleState.PAIRED, recovered.state)
        assertTrue(recovered.canSignAndUpload)
        assertEquals("jwt-p4", settings.verifiedDeviceTokenSync())
        assertEquals(deletesAfterInitialOpen, deleteCount.get())
        assertEquals(0, migrationCount.get())
    }

    // ------------------------------------------------------------------------
    // L1: a legacy install adopts its durable
    // enrolment key in the running process; a removal notice made after that must bind to that key.
    // ------------------------------------------------------------------------

    private val enrollmentKeyPref = stringPreferencesKey("enrollment_key")

    private fun legacyStore(): RecordingDataStore = RecordingDataStore(
        preferencesOf(
            stringPreferencesKey("device_id") to "dev-legacy",
            stringPreferencesKey("child_id") to "child-legacy",
        ),
    )

    private fun legacyDisk(): SplitDisk = SplitDisk().apply {
        durable["device_token"] = "jwt-legacy"
        durable["hmac_secret"] = "hmac-legacy"
    }

    /** The receiver's own route: the real coordinator, bound through the key read the receiver uses. */
    private fun newRemovalNotice(settings: AgentSettings): PendingProtectionRemoved? {
        var queued: PendingProtectionRemoved? = null
        GuardianAdminOnDisabledCoordinator.handleSanctionedRemoval(
            outcome = AdminDisabledOutcome.SANCTIONED_PARENT_REMOVAL,
            removedAtMs = 1_766_300_000_000L,
            consumePinVerified = { true },
            readDeviceId = settings::deviceIdSync,
            readEnrollmentKey = settings::enrollmentKeySync,
            resolvePinStatus = { ParentPinStatus.SET },
            enqueue = { queued = it },
            sendNow = {},
        )
        return queued
    }

    private suspend fun passes(settings: AgentSettings, ds: DataStore<Preferences>, notice: PendingProtectionRemoved, count: Int): Pair<List<String>, Int> {
        val durable = suspend { ds.data.first()[enrollmentKeyPref] }
        val store = InMemoryProtectionRemovedStore(notice, readCurrentEnrollmentKey = { runBlocking { durable() } })
        var posts = 0
        val outcomes = (1..count).map {
            ProtectionRemovedDispatcher(
                readPending = store::readPending,
                clearPendingIfMatches = store::clearPendingIfMatches,
                isEventDelivered = store::isEventDelivered,
                isEventRejected = store::isEventRejected,
                recordSentAndClearIfMatches = { store.recordSentAndClearIfMatches(it) },
                recordRejectedAndClearIfMatches = { store.recordRejectedAndClearIfMatches(it) },
                markObservedInactiveIfMatches = store::markObservedInactiveIfMatches,
                isPaired = { settings.classifyPairingState().canSignAndUpload },
                readDeviceId = settings::deviceId,
                readEnrollmentKey = settings::enrollmentKey,
                isAdminActive = { false },
                readPinStatus = { ParentPinStatus.SET },
                readPairingState = { settings.classifyPairingState().state },
                confirmPreSend = {
                    store.confirmPreSendEligibility(
                        expected = it,
                        freshPairingState = settings.classifyPairingState().state,
                        freshDeviceId = settings.deviceId(),
                        freshEnrollmentKey = durable(),
                        hasDurableEnrollmentKey = durable() != null,
                    )
                },
            ).dispatch { _, _ -> posts += 1 }.name
        }
        return outcomes to posts
    }

    private fun adoptedNoticeDeliversOnce(firstRead: suspend (AgentSettings) -> String?) = runBlocking {
        val ds = legacyStore()
        val settings = newSettings(legacyDisk(), ds)

        // The first adoption attempt fails, and a key read happens while the install is still legacy.
        ds.failNextUpdate = true
        assertFalse(settings.classifyPairingState().canSignAndUpload)
        assertNull("the failed attempt must leave no durable key", ds.state.value[enrollmentKeyPref])
        ds.failNextUpdate = true
        assertEquals("only the device id is known yet", "dev-legacy", firstRead(settings))
        assertNull(ds.state.value[enrollmentKeyPref])
        ds.failNextUpdate = false

        // A later pass adopts in the same process.
        assertEquals(PairingLifecycleState.PAIRED, settings.classifyPairingState().state)
        val durableKey = ds.state.value[enrollmentKeyPref]
        assertNotNull(durableKey)

        val notice = newRemovalNotice(settings)
        assertNotNull("the notice must be queued", notice)
        assertEquals("a notice made after adoption binds to the durable key", durableKey, notice!!.enrollmentKey)
        val (outcomes, posts) = passes(settings, ds, notice, 2)
        assertEquals(listOf("SENT", "ALREADY_DONE"), outcomes)
        assertEquals(1, posts)
    }

    @Test
    fun `L1 - notice after same-process adoption delivers once when the receiver key read came first`() =
        adoptedNoticeDeliversOnce { it.enrollmentKeySync() }

    @Test
    fun `L1 - notice after same-process adoption delivers once when the worker key read came first`() =
        adoptedNoticeDeliversOnce { it.enrollmentKey() }

    @Test
    fun `L1 - a key read started before adoption and finished after it cannot bring the old value back`() = runBlocking {
        val inner = legacyStore()
        val release = CompletableDeferred<Unit>()
        val held = CompletableDeferred<Unit>()
        val holdNextKeyRead = AtomicBoolean(false)
        val readsAfterArming = AtomicInteger(0)
        val gated = object : DataStore<Preferences> by inner {
            override val data: Flow<Preferences> = flow {
                val snapshot = inner.data.first()
                // Reads of enrollmentKey() after a failed adoption: the re-classification, then the key itself.
                if (holdNextKeyRead.get() && inner.updateFailures.get() == 1 && readsAfterArming.incrementAndGet() == 2) {
                    holdNextKeyRead.set(false)
                    held.complete(Unit)
                    release.await()
                }
                emit(snapshot)
            }
        }
        val settings = newSettings(legacyDisk(), gated)
        inner.failNextUpdate = true
        holdNextKeyRead.set(true)
        val oldRead = launch(start = CoroutineStart.UNDISPATCHED) { settings.enrollmentKey() }
        held.await()
        assertNull(inner.state.value[enrollmentKeyPref])

        assertEquals(PairingLifecycleState.PAIRED, settings.classifyPairingState().state)
        val durableKey = inner.state.value[enrollmentKeyPref]
        assertNotNull(durableKey)
        release.complete(Unit)
        oldRead.join()

        assertEquals(durableKey, newRemovalNotice(settings)?.enrollmentKey)
        assertEquals(durableKey, settings.enrollmentKey())
    }

    @Test
    fun `L1 - a notice made before adoption is held through adoption, never rebound and never sent`() = runBlocking {
        val ds = legacyStore()
        val settings = newSettings(legacyDisk(), ds)
        ds.failNextUpdate = true
        assertFalse(settings.classifyPairingState().canSignAndUpload)

        val notice = newRemovalNotice(settings)
        assertNotNull("without a durable key the notice is still queued, to be held", notice)
        assertEquals("dev-legacy", notice!!.enrollmentKey)

        assertEquals(PairingLifecycleState.PAIRED, settings.classifyPairingState().state)
        val (outcomes, posts) = passes(settings, ds, notice, 3)
        assertEquals(List(3) { "HOLD_LEGACY_BOUND" }, outcomes)
        assertEquals(0, posts)
    }

    @Test
    fun `L1 control - a freshly paired install binds and delivers once`() = runBlocking {
        val ds = RecordingDataStore()
        val settings = newSettings(SplitDisk(), ds)
        assertTrue(settings.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
        val notice = newRemovalNotice(settings)
        assertEquals(ds.state.value[enrollmentKeyPref], notice?.enrollmentKey)
        val (outcomes, posts) = passes(settings, ds, notice!!, 2)
        assertEquals(listOf("SENT", "ALREADY_DONE"), outcomes)
        assertEquals(1, posts)
    }
}
