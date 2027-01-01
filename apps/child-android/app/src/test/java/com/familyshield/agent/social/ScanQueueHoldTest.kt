package com.familyshield.agent.social

import android.content.Context
import android.content.SharedPreferences
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.emptyPreferences
import androidx.datastore.preferences.core.stringPreferencesKey
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WaitingData
import com.familyshield.agent.data.db.PendingScanDao
import com.familyshield.agent.data.db.PendingScanEntity
import com.familyshield.agent.data.db.SmsHarvestOccurrenceEntity
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SocialScanBatchDto
import com.familyshield.agent.network.dto.SocialScanBatchResultDto
import com.familyshield.agent.network.dto.SocialScanItemResultDto
import com.familyshield.agent.security.NoopSharedPreferences
import com.familyshield.agent.security.PinAttemptStorage
import com.familyshield.agent.security.PinAttemptStore
import com.familyshield.agent.security.SecureStore
import com.familyshield.agent.security.SecureStoreOpener
import com.familyshield.agent.setup.PairingLifecycleState
import com.familyshield.agent.setup.PairingSeal
import java.io.IOException
import java.util.Collections
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * Piece 3: queue hold states vs confirmed S0 unlink across all 4 entry points
 * (`Claude 2.1`), `A15`-`A18` purge/restart ordering, `A20` TTL/consent/monitoring removal,
 * pre-v9 unstamped (`scanScope == null`) rows (`Claude Row A`), and Decision 3 `S2` collection.
 */
class ScanQueueHoldTest {

    private class MutableDisk(
        val durable: MutableMap<String, String> = Collections.synchronizedMap(mutableMapOf()),
        val unreadable: AtomicBoolean = AtomicBoolean(false),
    )

    private class MemPrefs(
        private val map: MutableMap<String, Any?> = Collections.synchronizedMap(mutableMapOf()),
    ) : SharedPreferences {
        override fun getAll(): MutableMap<String, *> = HashMap(map)
        override fun getString(k: String?, def: String?): String? = (map[k] as? String) ?: def
        override fun getStringSet(k: String?, def: MutableSet<String>?): MutableSet<String>? = def
        override fun getInt(k: String?, def: Int): Int = (map[k] as? Int) ?: def
        override fun getLong(k: String?, def: Long): Long = (map[k] as? Long) ?: def
        override fun getFloat(k: String?, def: Float): Float = (map[k] as? Float) ?: def
        override fun getBoolean(k: String?, def: Boolean): Boolean = (map[k] as? Boolean) ?: def
        override fun contains(k: String?): Boolean = map.containsKey(k)
        override fun registerOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun unregisterOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            private val staged = mutableMapOf<String, Any?>()
            override fun putString(k: String?, v: String?) = apply { if (k != null) staged[k] = v }
            override fun putStringSet(k: String?, v: MutableSet<String>?) = this
            override fun putInt(k: String?, v: Int) = apply { if (k != null) staged[k] = v }
            override fun putLong(k: String?, v: Long) = apply { if (k != null) staged[k] = v }
            override fun putFloat(k: String?, v: Float) = apply { if (k != null) staged[k] = v }
            override fun putBoolean(k: String?, v: Boolean) = apply { if (k != null) staged[k] = v }
            override fun remove(k: String?) = apply { if (k != null) staged[k] = null }
            override fun clear() = apply { map.clear() }
            override fun commit(): Boolean {
                staged.forEach { (k, v) -> if (v == null) map.remove(k) else map[k] = v }
                return true
            }
            override fun apply() { commit() }
        }
    }

    private class FakeDataStore : DataStore<Preferences> {
        val state = MutableStateFlow(emptyPreferences())
        var failNextUpdate = false
        override val data: Flow<Preferences> = state.map { it }
        override suspend fun updateData(transform: suspend (t: Preferences) -> Preferences): Preferences {
            if (failNextUpdate) {
                failNextUpdate = false
                throw IOException("DataStore second-write failure")
            }
            val next = transform(state.value)
            state.value = next
            return next
        }
    }

    private class FakeDao(initial: List<PendingScanEntity> = emptyList()) : PendingScanDao {
        val rows = Collections.synchronizedList(initial.toMutableList())
        private var nextId = (initial.maxOfOrNull { it.id } ?: 0L) + 1L
        var interruptAfterOneDeleteInDeleteOtherScopes = false

        override suspend fun insert(scan: PendingScanEntity): Long = synchronized(rows) {
            val id = nextId++
            rows += scan.copy(id = id)
            id
        }

        override suspend fun insertOccurrenceMarker(marker: SmsHarvestOccurrenceEntity): Long = 1L
        override suspend fun pruneOccurrenceMarkers(stage: String, keep: Int, maxPrunableTs: Long) {}
        override suspend fun scanMarksBetween(from: String, until: String): List<String> = emptyList()
        override suspend fun oldest(limit: Int): List<PendingScanEntity> = synchronized(rows) {
            rows.sortedBy { it.createdAt }.take(limit)
        }
        override suspend fun newestForScope(scope: String, notAfter: Long, limit: Int): List<PendingScanEntity> =
            rows.filter { it.scanScope == scope && it.createdAt <= notAfter }.sortedBy { it.createdAt }.takeLast(limit).reversed()
        override suspend fun oldestForScope(scope: String, limit: Int): List<PendingScanEntity> = synchronized(rows) {
            rows.filter { it.scanScope == scope }.sortedBy { it.createdAt }.take(limit)
        }
        override suspend fun delete(id: Long) { synchronized(rows) { rows.removeIf { it.id == id } } }
        override suspend fun bumpAttempts(id: Long) {
            synchronized(rows) {
                val i = rows.indexOfFirst { it.id == id }
                if (i >= 0) rows[i] = rows[i].copy(attempts = rows[i].attempts + 1)
            }
        }
        override suspend fun setEventId(id: Long, eventId: String) = Unit
        override suspend fun count(): Int = synchronized(rows) { rows.size }
        override suspend fun countForScope(scope: String): Int = synchronized(rows) { rows.count { it.scanScope == scope } }
        override suspend fun deleteOtherScopes(scope: String): Int = synchronized(rows) {
            val victims = rows.filter { it.scanScope != scope }.toList()
            if (interruptAfterOneDeleteInDeleteOtherScopes && victims.isNotEmpty()) {
                interruptAfterOneDeleteInDeleteOtherScopes = false
                rows.remove(victims.first())
                throw IllegalStateException("Simulated crash mid-cleanup (A17)")
            }
            rows.removeAll { it.scanScope != scope }
            victims.size
        }
        override suspend fun deleteForAppUpTo(app: String, upTo: Long): Int = 0
        override suspend fun newestOf(app: String): Long? = null
        override suspend fun deleteForApp(app: String): Int = synchronized(rows) {
            val before = rows.size
            rows.removeIf { it.app == app }
            before - rows.size
        }
        override suspend fun deleteAll(): Int = synchronized(rows) {
            val before = rows.size
            rows.clear()
            before
        }
        override suspend fun deleteOldestOfFullestChat(): Int = 0
        override suspend fun apps(): List<String> = emptyList()
        override suspend fun purge(olderThanMs: Long, maxAttempts: Int): Int = synchronized(rows) {
            val before = rows.size
            rows.removeIf { it.createdAt <= olderThanMs || it.attempts >= maxAttempts }
            before - rows.size
        }
    }

    private fun openSecure(disk: MutableDisk): SecureStore = SecureStore {
        if (disk.unreadable.get()) {
            SecureStoreOpener(
                openEncrypted = { throw IllegalStateException("Keystore unreadable") },
                openPlain = { MemPrefs() },
                empty = { NoopSharedPreferences() },
                deleteFile = {},
                entries = { s -> s.all.filterValues { it is String }.mapValues { it.value as String } },
                contains = { s, k -> s.contains(k) },
                putAll = { s, vals -> s.edit().apply { vals.forEach { (k, v) -> putString(k, v) } }.commit() },
                log = { _, _ -> },
            )
        } else {
            val backing = disk.durable
            val prefs = object : SharedPreferences by MemPrefs(Collections.synchronizedMap(HashMap<String, Any?>(backing))) {
                override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
                    private val staged = mutableMapOf<String, String?>()
                    override fun putString(k: String?, v: String?) = apply { if (k != null) staged[k] = v }
                    override fun putStringSet(k: String?, v: MutableSet<String>?) = this
                    override fun putInt(k: String?, v: Int) = this
                    override fun putLong(k: String?, v: Long) = this
                    override fun putFloat(k: String?, v: Float) = this
                    override fun putBoolean(k: String?, v: Boolean) = this
                    override fun remove(k: String?) = apply { if (k != null) staged[k] = null }
                    override fun clear() = apply { backing.clear() }
                    override fun commit(): Boolean {
                        if (disk.unreadable.get()) throw IllegalStateException("Keystore unavailable")
                        staged.forEach { (k, v) -> if (v == null) backing.remove(k) else backing[k] = v }
                        return true
                    }
                    override fun apply() { commit() }
                }
                override fun getString(k: String?, def: String?): String? {
                    if (disk.unreadable.get()) throw IllegalStateException("Keystore unavailable")
                    return backing[k] ?: def
                }
                override fun getAll(): MutableMap<String, *> {
                    if (disk.unreadable.get()) throw IllegalStateException("Keystore unavailable")
                    return HashMap(backing)
                }
                override fun contains(k: String?): Boolean {
                    if (disk.unreadable.get()) throw IllegalStateException("Keystore unavailable")
                    return backing.containsKey(k)
                }
            }
            SecureStoreOpener(
                openEncrypted = { prefs },
                openPlain = { MemPrefs() },
                empty = { NoopSharedPreferences() },
                deleteFile = {},
                entries = { s -> s.all.filterValues { it is String }.mapValues { it.value as String } },
                contains = { s, k -> s.contains(k) },
                putAll = { s, vals -> s.edit().apply { vals.forEach { (k, v) -> putString(k, v) } }.commit() },
                log = { _, _ -> },
            )
        }
    }

    private fun newSettings(disk: MutableDisk, ds: FakeDataStore, seq: AtomicInteger = AtomicInteger(0)): AgentSettings {
        val pinMap = mutableMapOf<String, String?>()
        val pins = PinAttemptStore(object : PinAttemptStorage {
            override fun get(key: String): String? = pinMap[key]
            override fun put(key: String, value: String?) { if (value == null) pinMap.remove(key) else pinMap[key] = value }
        })
        return AgentSettings(
            context = Mockito.mock(Context::class.java),
            secure = openSecure(disk),
            pinAttempts = pins,
            store = ds,
            markUpgradeMigrated = {},
            testAfterClearHook = {},
            testAfterSaveHook = {},
            uuidGenerator = { "id-${seq.incrementAndGet()}" },
        )
    }

    private fun newQueue(
        settings: AgentSettings,
        dao: FakeDao,
        posts: CopyOnWriteArrayList<SocialScanBatchDto> = CopyOnWriteArrayList(),
        consentPaused: AtomicBoolean = AtomicBoolean(false),
        protectionEnded: AtomicBoolean = AtomicBoolean(false),
        appEnabled: AtomicBoolean = AtomicBoolean(true),
        pauses: AtomicLong = AtomicLong(0),
    ): SocialScanQueue {
        val api = object : ApiService by Mockito.mock(ApiService::class.java) {
            override suspend fun postSocialScanBatch(batch: SocialScanBatchDto, planVersion: Int?): SocialScanBatchResultDto {
                posts += batch
                return SocialScanBatchResultDto(batch.items.map { SocialScanItemResultDto(ok = true) })
            }
        }
        val consent = Mockito.mock(ConsentState::class.java)
        Mockito.`when`(consent.isPaused()).thenAnswer { consentPaused.get() }
        Mockito.`when`(consent.pauseEpoch()).thenAnswer { pauses.get() }
        Mockito.`when`(consent.removalReleased()).thenAnswer { protectionEnded.get() }
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled(Mockito.anyString())).thenAnswer { appEnabled.get() }
        return SocialScanQueue(api, settings, rules, dao, Mockito.mock(Context::class.java), consent)
    }

    /** ADR-0073 (Ahmed on #1575): what the phone has checked is forgotten with every pause. */
    @Test
    fun `a pause and the end of protection empty the memory of checked messages`() = runBlocking {
        val disk = MutableDisk()
        val settings = newSettings(disk, FakeDataStore())
        assertTrue(settings.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
        val dao = FakeDao(emptyList())
        val paused = AtomicBoolean(false)
        val pauses = AtomicLong(0)
        val queue = newQueue(settings, dao, consentPaused = paused, pauses = pauses)
        var now = System.currentTimeMillis()
        /** One more copy of the same message. True when it is checked. Two sources in turn, so a kept memory would match. */
        suspend fun checked(source: String): Boolean {
            now += 1_000L
            queue.enqueueDurable("whatsapp", "Alex", "ok", now, source, "$source-$now", readAtMs = now)
            return dao.rows.toList().any { it.createdAt == now }
        }

        assertTrue("first copy", checked("notification"))
        pauses.incrementAndGet()
        assertTrue("a pause that ended before the queue ran", checked("screen"))

        // The end of protection is a pause too. This time a message comes while it lasts.
        paused.set(true)
        assertFalse("nothing is taken during the pause", checked("notification"))
        paused.set(false)
        assertTrue("after the end of protection", checked("notification"))

        assertFalse("without any of this the copy is known", checked("screen"))
    }

    @Test
    fun `all four queue entry points preserve held rows across S2 and all four ways into S3`() = runBlocking {
        val now = System.currentTimeMillis()
        suspend fun verifyHoldPreservesRows(setupHold: suspend (MutableDisk, FakeDataStore) -> AgentSettings) {
            val disk = MutableDisk()
            val ds = FakeDataStore()
            val heldRow = PendingScanEntity(1, "whatsapp", "c", "held msg", "notification", now, scanScope = "child-A:dev-A")
            val dao = FakeDao(listOf(heldRow))
            val settings = setupHold(disk, ds)
            val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
            val queue = newQueue(settings, dao, posts)

            // All 4 queue entry points MUST leave row count = 1 and upload = 0
            assertFalse(queue.enqueueDurable("whatsapp", "c", "new msg", nowMs = now + 1000))
            assertEquals(1, dao.count())
            queue.flush()
            assertEquals(1, dao.count())
            queue.reconcileLifecycle()
            assertEquals(1, dao.count())
            assertEquals(1, queue.pendingCountForCurrentScope())
            assertEquals(1, queue.pendingCount())
            assertTrue("Zero uploads on hold state", posts.isEmpty())
        }

        // Way 1: S3 by KEY_PAIRING_REQUIRED flag
        verifyHoldPreservesRows { disk, ds ->
            val s = newSettings(disk, ds)
            assertTrue(s.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
            ds.updateData { it.toMutablePreferences().apply { set(booleanPreferencesKey("pairing_required"), true) } }
            newSettings(disk, ds)
        }
        // Way 2: S3 by lost credential on readable store
        verifyHoldPreservesRows { disk, ds ->
            val s = newSettings(disk, ds)
            assertTrue(s.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
            disk.durable.clear()
            newSettings(disk, ds)
        }
        // Way 3: S3 by seal mismatch / split credential (A14)
        verifyHoldPreservesRows { disk, ds ->
            val s = newSettings(disk, ds)
            assertTrue(s.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
            disk.durable["device_token"] = "wrong-token"
            newSettings(disk, ds)
        }
        // Way 4: S3 by settled interruption (S4->S3)
        verifyHoldPreservesRows { disk, ds ->
            val s = newSettings(disk, ds)
            assertTrue(s.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
            ds.updateData { it.toMutablePreferences().apply { set(stringPreferencesKey("pairing_transition_pending"), "pend-1") } }
            newSettings(disk, ds)
        }
        // Way 5: S2 (unreadable store)
        verifyHoldPreservesRows { disk, ds ->
            val s = newSettings(disk, ds)
            assertTrue(s.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
            disk.unreadable.set(true)
            newSettings(disk, ds)
        }
    }

    @Test
    fun `S0 confirmed unlink via clearPairing purges rows cleanly`() = runBlocking {
        val disk = MutableDisk()
        val ds = FakeDataStore()
        val settings = newSettings(disk, ds)
        assertTrue(settings.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
        val now = System.currentTimeMillis()
        val dao = FakeDao(listOf(PendingScanEntity(1, "whatsapp", "c", "row A", "notification", now, scanScope = "child-A:dev-A")))
        val queue = newQueue(settings, dao)

        settings.clearPairing()
        assertEquals(PairingLifecycleState.UNPAIRED, settings.classifyPairingState().state)
        queue.reconcileLifecycle()
        assertEquals(0, dao.count())
    }

    @Test
    fun `A15 to A18 interruption ordering and interrupted cleanup retain earlier rows with zero cross-pairing sends`() = runBlocking {
        val now = System.currentTimeMillis()
        val disk = MutableDisk()
        val ds = FakeDataStore()
        val s = newSettings(disk, ds)
        assertTrue(s.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
        val dao = FakeDao(
            listOf(
                PendingScanEntity(1, "whatsapp", "c", "A-1", "notification", now, scanScope = "child-A:dev-A"),
                PendingScanEntity(2, "whatsapp", "c", "A-2", "notification", now + 1, scanScope = "child-A:dev-A"),
                PendingScanEntity(3, "whatsapp", "c", "unstamped-v8", "notification", now + 2, scanScope = null),
            ),
        )

        // Enter S3 (lost cred), start re-pair B, fail 2nd write immediately before final commit (A15 / A18)
        disk.durable.clear()
        val s3 = newSettings(disk, ds)
        assertEquals(PairingLifecycleState.PAIRING_REQUIRED, s3.classifyPairingState().state)
        s3.onBeforeFinalCommitForTesting = { ds.failNextUpdate = true }
        assertFalse(s3.savePairing("https://example.test", "jwt-B", "dev-B", "child-B", "hmac-B"))

        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val cold1 = newSettings(disk, ds)
        val q1 = newQueue(cold1, dao, posts)
        q1.flush()
        assertEquals("A15/A18: all 3 prior/unstamped rows stay intact, 0 sent", 3, dao.count())
        assertTrue(posts.isEmpty())

        // Complete savePairing(B) before background queue listener runs (A16), then enqueue B-1 & crash mid-cleanup (A17)
        val coldB = newSettings(disk, ds)
        assertTrue(coldB.savePairing("https://example.test", "jwt-B", "dev-B", "child-B", "hmac-B"))
        val qAfterB = newQueue(coldB, dao, posts)
        assertTrue(qAfterB.enqueueDurable("whatsapp", "c", "B-1", nowMs = now + 10, source = "notification"))
        assertEquals("A16: A-1, A-2, unstamped, and B-1 all present before cleanup", 4, dao.count())

        // Simulate A17 partial cleanup (deletes 1 old row, throws before finishing others) + 2 restarts
        dao.interruptAfterOneDeleteInDeleteOtherScopes = true
        val restart1 = newQueue(newSettings(disk, ds), dao, posts)
        restart1.reconcileLifecycle() // interrupted after 1 old row removed; B-1 untouched!
        assertEquals(3, dao.count())
        assertEquals(1, dao.countForScope("child-B:dev-B"))

        // Second restart completes cleanup & delivers ONLY B-1 (never A-1, A-2, or unstamped-v8!)
        val restart2 = newQueue(newSettings(disk, ds), dao, posts)
        restart2.flush()
        assertEquals(0, dao.count())
        assertEquals(1, posts.size)
        assertEquals(listOf("B-1"), posts.single().items.map { it.text })
        assertEquals("child-B", posts.single().items.single().childId)
    }

    @Test
    fun `Decision 3 S2 collects only with verified in-process scope plus current consent and pauses otherwise`() = runBlocking {
        val now = System.currentTimeMillis()
        val disk = MutableDisk()
        val ds = FakeDataStore()
        val consentPaused = AtomicBoolean(false)
        val settings = newSettings(disk, ds)
        assertTrue(settings.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
        val dao = FakeDao()
        val posts = CopyOnWriteArrayList<SocialScanBatchDto>()
        val protectionEnded = AtomicBoolean(false)
        val queue = newQueue(settings, dao, posts, consentPaused = consentPaused, protectionEnded = protectionEnded)

        // S2 after verified S1 in-process + active consent -> admits locally under A scope, 0 upload
        disk.unreadable.set(true)
        assertTrue(queue.enqueueDurable("whatsapp", "c", "offline-S2", nowMs = now, source = "notification"))
        assertEquals(1, dao.count())
        assertEquals("child-A:dev-A", dao.rows.single().scanScope)
        queue.flush()
        assertTrue("No upload in S2", posts.isEmpty())

        // Paused in S2 -> stops collection and keeps the held row (rule of #2307: a pause alone deletes nothing)
        consentPaused.set(true)
        assertFalse(queue.enqueueDurable("whatsapp", "c", "paused", nowMs = now + 1, source = "notification"))
        assertEquals(1, dao.count())

        // Consent withdrawn, the server's word "final", in S2 -> deletes the held row per A20
        protectionEnded.set(true)
        assertFalse(queue.enqueueDurable("whatsapp", "c", "consent-off", nowMs = now + 1, source = "notification"))
        assertEquals(0, dao.count())
        protectionEnded.set(false)

        // Cold restart in S2 (inProcessVerifiedScope == null) -> pauses new collection even when consent active
        consentPaused.set(false)
        val coldS2Queue = newQueue(newSettings(disk, ds), dao, posts, consentPaused = consentPaused)
        assertFalse(coldS2Queue.enqueueDurable("whatsapp", "c", "cold-S2", nowMs = now + 2, source = "notification"))
        assertEquals(0, dao.count())
    }

    @Test
    fun `A20 held rows expire via existing TTL and clear on monitoring off`() = runBlocking {
        val now = System.currentTimeMillis()
        val disk = MutableDisk()
        val ds = FakeDataStore()
        val settings = newSettings(disk, ds)
        assertTrue(settings.savePairing("https://example.test", "jwt-A", "dev-A", "child-A", "hmac-A"))
        disk.unreadable.set(true) // Hold S2

        val expiredOld = now - WaitingData.MAX_AGE_MS - 1_000L
        val dao = FakeDao(
            listOf(
                PendingScanEntity(1, "whatsapp", "c", "expired", "notification", expiredOld, scanScope = "child-A:dev-A"),
                PendingScanEntity(2, "telegram", "c", "fresh-tg", "notification", now, scanScope = "child-A:dev-A"),
            ),
        )
        val appEnabled = AtomicBoolean(true)
        val queue = newQueue(newSettings(disk, ds), dao, appEnabled = appEnabled)

        // Flush during S2 expires ONLY the TTL-exceeded row, preserving fresh-tg
        queue.flush()
        assertEquals(listOf("fresh-tg"), dao.rows.map { it.text })

        // Turning monitoring off for telegram clears telegram rows cleanly (A20)
        appEnabled.set(false)
        queue.clearForMonitoringDisabled("telegram")
        assertEquals(0, dao.count())
    }
}
