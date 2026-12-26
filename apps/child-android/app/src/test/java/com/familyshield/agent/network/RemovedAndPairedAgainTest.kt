package com.familyshield.agent.network

import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.db.PendingScanDao
import com.familyshield.agent.data.db.PendingScanEntity
import com.familyshield.agent.recovery.ServiceRecoveryPolicy
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.security.NoopSharedPreferences
import com.familyshield.agent.security.ParentPinStatus
import com.familyshield.agent.security.ParentPinStore
import com.familyshield.agent.security.PinAttemptStorage
import com.familyshield.agent.security.PinAttemptStore
import com.familyshield.agent.security.SecureStore
import com.familyshield.agent.security.SecureStoreOpener
import com.familyshield.agent.security.SharedPrefsParentPinMarkerStore
import com.familyshield.agent.setup.AppInfoSharing
import com.familyshield.agent.social.ScanQueuePolicy
import com.familyshield.agent.social.SocialScanQueue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** Removal and the next pairing with the real settings, PIN store and removal steps; each [Phone] is one app start. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class RemovedAndPairedAgainTest {

    private val context: Context get() = RuntimeEnvironment.getApplication()

    private val disk = object : DataStore<Preferences> {
        private val saved = MutableStateFlow(emptyPreferences())

        /** Called once, between reading the settings and handing them over. */
        var afterRead: (suspend () -> Unit)? = null
        override val data = flow {
            val read = saved.value
            afterRead?.let { afterRead = null; it() }
            emit(read)
        }
        val value: Preferences get() = saved.value
        override suspend fun updateData(transform: suspend (Preferences) -> Preferences): Preferences =
            transform(saved.value).also { saved.value = it }
    }
    private var notices = 0
    private var adminActive = false

    private val tries = mutableMapOf<String, String?>()
    private val attempts = PinAttemptStore(object : PinAttemptStorage {
        override fun get(key: String): String? = tries[key]
        override fun put(key: String, value: String?) { if (!keystoreBroken) tries[key] = value }
    })

    /** The encrypted file cannot be opened until it is deleted. */
    private var damaged = false

    /** Not even a new encrypted file can be opened. */
    private var keystoreBroken = false

    /** With [realClear] the removal clears every store of the pairing, as on a phone. */
    private inner class Phone(realClear: Boolean = false) {
        private val file: SharedPreferences get() = context.getSharedPreferences("test_secure", Context.MODE_PRIVATE)
        val secure = SecureStore {
            SecureStoreOpener<SharedPreferences>(
                openEncrypted = { check(!damaged && !keystoreBroken); file },
                openPlain = { context.getSharedPreferences("test_plain", Context.MODE_PRIVATE) },
                empty = { NoopSharedPreferences() },
                deleteFile = { if (it == "osra_secure_store") { file.edit().clear().commit(); damaged = false } },
                entries = { emptyMap() },
                contains = { store, key -> store.contains(key) },
                putAll = { _, _ -> },
                preservePrimaryOnFailure = {
                    SharedPrefsParentPinMarkerStore(context).readMarker().present ||
                        disk.value.asMap().keys.any { it.name == "device_id" }
                },
            )
        }
        val pin = ParentPinStore(context, secure)
        var duringClear: () -> Unit = {}
        val settings = AgentSettings(
            context = context,
            secure = secure,
            pinAttempts = attempts,
            store = disk,
            markUpgradeMigrated = {},
            testAfterClearHook = { SharedPrefsParentPinMarkerStore(context).clearCommitted(); duringClear() }.takeUnless { realClear },
            testAfterSaveHook = {},
        )
        val unlinker = DeviceUnlinker(
            context,
            settings,
            Mockito.mock(RuleRepository::class.java),
            Mockito.mock(DeviceAdminManager::class.java).also { admin ->
                Mockito.`when`(admin.isAdminActive()).thenAnswer { adminActive }
            },
            pin,
        ).apply { showNotice = { notices++ } }

        /** What FamilyShieldApp does. */
        suspend fun start() = apply {
            val asked = settings.pairingGenerationSync()
            if (settings.unlinkPending()) unlinker.unlink(asked)
        }

        /** The server says that the pairing of this moment was removed. */
        suspend fun remove() = unlinker.unlink(settings.pairingGenerationSync())

        suspend fun pair(id: String) = settings.savePairing("https://example.test", "jwt-$id", id, "child-$id", "hmac-$id")

        fun pinStatus(id: String) = pin.resolveStatus(id, setupCompletedOnce = false)
    }

    /** [change] is under way when a reading begins, and has ended before that reading does. */
    private suspend fun readingOutlivesTheChange(phone: Phone, hold: ((suspend () -> Unit)?) -> Unit, change: suspend () -> Unit) =
        coroutineScope {
            val underWay = CompletableDeferred<Unit>()
            val goOn = CompletableDeferred<Unit>()
            hold { underWay.complete(Unit); goOn.await() }
            val changing = async(Dispatchers.IO) { change() }
            underWay.await()
            hold(null)
            val hasRead = CompletableDeferred<Unit>()
            val finish = CompletableDeferred<Unit>()
            disk.afterRead = { hasRead.complete(Unit); finish.await() }
            val reading = async { phone.settings.classifyPairingState() }
            hasRead.await()
            goOn.complete(Unit)
            changing.await()
            finish.complete(Unit)
            reading.await()
        }

    @Test
    fun `a reading that began before the pairing was saved does not outlive it`() = runBlocking {
        val phone = Phone().start()
        readingOutlivesTheChange(phone, { phone.settings.onBeforeFinalCommitForTesting = it }) { assertTrue(phone.pair("dev-A")) }
        assertTrue("location may start", phone.settings.isManagedToStartNewSync())
        assertTrue("messages may be sent", phone.settings.isSignAndUploadAllowedSync())
    }

    @Test
    fun `a reading that began before the removal does not outlive it`() = runBlocking {
        val phone = Phone().start()
        assertTrue(phone.pair("dev-A"))
        val hold = { wait: (suspend () -> Unit)? -> phone.duringClear = { wait?.let { runBlocking { it() } } } }
        readingOutlivesTheChange(phone, hold) { phone.settings.clearPairing() }
        assertFalse("the phone no longer counts as paired", phone.settings.isManagedWhenAlreadyActiveSync())
    }

    private suspend fun pairedWithPin(): Phone = Phone().start().also {
        assertTrue(it.pair("dev-A"))
        assertTrue(it.pin.set("4829", "dev-A"))
    }

    private suspend fun assertCleanNewPairing(phone: Phone) {
        assertTrue(phone.pair("dev-B"))
        assertEquals("wrong tries of the old family do not count", 0, attempts.read().failures)
        assertFalse(phone.settings.unlinkPendingSync())
        assertFalse("the sentence goes with the new pairing", phone.settings.removedFromFamily())
        assertEquals("a new PIN is asked for", ParentPinStatus.CONFIRMED_ABSENT, phone.pinStatus("dev-B"))
        assertTrue(phone.pin.set("7351", "dev-B"))
        val next = Phone().start()
        assertEquals("still paired after a restart", "dev-B", next.settings.deviceId())
        assertTrue(next.pin.verify("7351"))
    }

    @Test
    fun `only the removal may delete the PIN store`() {
        val root = java.io.File("src/main/java").takeIf { it.isDirectory } ?: java.io.File("app/src/main/java")
        val callers = root.walkTopDown().filter { it.extension == "kt" && it.name != "ParentPinStore.kt" }
            .filter { file -> file.readText().let { "ParentPinStore" in it && Regex("""\b(pin|pinStore|parentPin|parentPinStore)(\(\))?\.clear\(\)""").containsMatchIn(it) } }
            .map { it.name }.toList()
        assertEquals(listOf("DeviceUnlinker.kt"), callers)
    }

    @Test
    fun `removed, then paired again without a restart, then a restart`() = runBlocking {
        val phone = pairedWithPin()
        assertFalse(phone.settings.removedFromFamily())
        phone.remove()
        assertTrue("the page says it", phone.settings.removedFromFamily())
        assertEquals(1, notices)
        assertCleanNewPairing(phone)
        assertEquals("no second notice", 1, notices)
    }

    /** Mutants: compare nothing in `whilePairedAs`; skip the lock in `savePairing`. */
    @Test
    fun `a removal of the old pairing leaves the new pairing alone`() = runBlocking {
        val phone = pairedWithPin()
        val old = phone.settings.pairingGenerationSync()
        assertTrue(phone.unlinker.unlink(old))
        assertCleanNewPairing(phone)
        assertFalse("the second reader of the same answer comes late", phone.unlinker.unlink(old))
        assertEquals("dev-B", phone.settings.deviceId())
        assertTrue(phone.pin.verify("7351"))
        assertEquals(1, notices)
    }

    @Test
    fun `a new pairing begun during a removal waits for it, then starts clean`() = runBlocking {
        val phone = pairedWithPin()
        val pairing = CompletableDeferred<Boolean>()
        phone.duringClear = { launch(Dispatchers.IO) { pairing.complete(phone.pair("dev-B")) }; Thread.sleep(300) }
        assertTrue(phone.remove())
        assertTrue(pairing.await())
        assertEquals("dev-B", phone.settings.deviceId())
        assertFalse(phone.settings.unlinkPendingSync())
        assertFalse(phone.settings.removedFromFamily())
        assertEquals("a new PIN is asked for", ParentPinStatus.CONFIRMED_ABSENT, phone.pinStatus("dev-B"))
        assertTrue("messages may be sent", phone.settings.isSignAndUploadAllowed())
    }

    @Test
    fun `a pairing that could not be cleared is still the one the server removed`() = runBlocking {
        val phone = pairedWithPin()
        val asked = phone.settings.pairingGenerationSync()
        phone.duringClear = { error("the disk is full") }
        phone.unlinker.unlink(asked)
        assertEquals("dev-A", phone.settings.deviceId())
        assertEquals("so the removal stays confirmed", asked, phone.settings.pairingGenerationSync())
        phone.duringClear = {}
        phone.unlinker.unlink(asked)
        assertTrue("and the next answer finishes it", phone.settings.removedFromFamily())
    }

    @Test
    fun `the secure store turns unreadable - the old PIN never comes back and nothing repeats`() = runBlocking {
        pairedWithPin()
        damaged = true
        val phone = Phone()
        phone.remove()
        assertFalse(phone.settings.unlinkPending())
        Phone().start()
        Phone().start()
        assertEquals("one notice", 1, notices)
        assertCleanNewPairing(Phone().start())
    }

    @Test
    fun `no secure store can be opened at all - one notice, and pairing works once it can`() = runBlocking {
        pairedWithPin()
        attempts.write(com.familyshield.agent.security.PinLockout.State(failures = 5))
        keystoreBroken = true
        Phone().remove()
        repeat(3) { Phone().start() }
        assertEquals(1, notices)
        keystoreBroken = false
        assertCleanNewPairing(Phone().start())
    }

    @Test
    fun `the admin stays on - no sentence, one notice, and the next pairing still starts clean`() = runBlocking {
        val phone = pairedWithPin()
        adminActive = true
        phone.remove()
        assertTrue(phone.settings.unlinkPendingSync())
        assertFalse("it cannot be uninstalled yet", phone.settings.removedFromFamily())
        Phone().start()
        assertEquals(1, notices)
        assertCleanNewPairing(Phone())
    }

    @Test
    fun `Pair again shows no sentence and keeps the PIN`() = runBlocking {
        val phone = pairedWithPin()
        phone.settings.clearPairing()
        assertFalse(phone.settings.removedFromFamily())
        assertTrue(phone.pin.verify("4829"))
        val next = Phone().start()
        assertFalse(next.settings.removedFromFamily())
        assertTrue(next.pin.verify("4829"))
        assertEquals(0, notices)
    }

    @Test
    fun `the answer about the app list goes with the removal, so the next family is asked`() = runBlocking {
        val answers = mapOf(
            AppInfoSharing.Choice.DECLINED to { AppInfoSharing.decline(context) },
            AppInfoSharing.Choice.AGREED to { AppInfoSharing.agree(context, minutesToday = 12) },
        )
        for ((answer, give) in answers) {
            val phone = Phone(realClear = true).start()
            assertTrue(phone.pair("dev-A"))
            give()
            assertEquals(answer, AppInfoSharing.choice(context))
            phone.remove()
            assertNull("the removal is through", Phone().settings.deviceId())
            assertEquals("$answer, then removed", AppInfoSharing.Choice.UNDECIDED, AppInfoSharing.choice(context))

            assertTrue(Phone(realClear = true).start().pair("dev-B"))
            assertEquals("asked again after pairing", AppInfoSharing.Choice.UNDECIDED, AppInfoSharing.choice(context))
            assertFalse("nothing is sent before the new yes", AppInfoSharing.isShared(context))
            Phone(realClear = true).start().remove()
        }
    }

    @Test
    fun `a final end belongs to the old pairing - the new one is protected after the next start too`() = runBlocking {
        val phone = pairedWithPin()
        val consent = ConsentState(phone.settings, context)
        consent.onReadRefused(428, FINAL_END)
        assertTrue(ConsentState(Phone().start().settings, context).removalReleased())

        phone.settings.clearPairing()
        assertNull("gone with the old pairing", Phone().start().settings.protectionEndSync())

        // Stored once more by a late answer, after the pairing was cleared.
        phone.settings.saveProtectionEnd("FINAL", 1L)
        assertTrue(phone.pair("dev-B"))
        val next = ConsentState(Phone().start().settings, context)
        assertNull(next.protectionEnd())
        assertFalse(next.removalReleased())
        assertTrue("collection waits for the server's yes", next.isPaused())
    }

    @Test
    fun `the app ends before the pairing is cleared - the next start protects again until the server confirms`() = runBlocking {
        pairedWithPin().settings.setUnlinkPending(true)

        val next = Phone().start()
        assertEquals("dev-A", next.settings.deviceId())
        assertTrue(next.pin.verify("4829"))
        val plan = ServiceRecoveryPolicy.plan(
            ServiceRecoveryPolicy.State(
                isPaired = next.settings.isManagedToStartNew(),
                consentPaused = false,
                unlinkPending = next.settings.unlinkPendingSync(),
                filterWanted = true,
                tunnelRunning = false,
                locationMayStart = true,
                locationRunning = false,
                lockActive = false,
                accessibilityEnabled = true,
                accessibilityBound = true,
            ),
        )
        assertTrue("the web filter comes back", plan.restartFilter)
        assertTrue("and the location", plan.restartLocation)
        next.remove()
        assertTrue("the server's next two answers remove it properly", next.settings.removedFromFamily())
        assertEquals(1, notices)
    }

    /** What a flagged message needs to reach the server: the real queue takes it in. */
    private suspend fun takesAMessage(settings: AgentSettings): Boolean {
        val stored = mutableListOf<PendingScanEntity>()
        val dao = object : PendingScanDao by Mockito.mock(PendingScanDao::class.java) {
            override suspend fun insert(scan: PendingScanEntity): Long { stored += scan; return stored.size.toLong() }
        }
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled("whatsapp")).thenReturn(true)
        val queue = SocialScanQueue(
            Mockito.mock(ApiService::class.java), settings, rules, dao, context, Mockito.mock(ConsentState::class.java),
        )
        return queue.enqueueDurable("whatsapp", "c", "a new line", source = ScanQueuePolicy.SOURCE_NOTIFICATION) &&
            stored.size == 1
    }

    private suspend fun startsLocation(settings: AgentSettings): Boolean = ServiceRecoveryPolicy.plan(
        ServiceRecoveryPolicy.State(
            isPaired = settings.isManagedToStartNew(),
            consentPaused = false,
            unlinkPending = settings.unlinkPendingSync(),
            filterWanted = false,
            tunnelRunning = false,
            locationMayStart = true,
            locationRunning = false,
            lockActive = false,
            accessibilityEnabled = true,
            accessibilityBound = true,
        ),
    ).restartLocation

    @Test
    fun `removed, then paired again - location starts and messages are checked, now and after a restart`() = runBlocking {
        for (adminStaysOn in listOf(false, true)) {
            val case = "device admin stays on: $adminStaysOn"
            val phone = Phone().start()
            assertTrue(phone.pair("dev-A"))
            adminActive = adminStaysOn
            phone.remove()
            assertFalse("$case, removed", startsLocation(phone.settings))
            assertFalse("$case, removed", takesAMessage(phone.settings))
            adminActive = false

            assertTrue(phone.pair("dev-B"))
            for (moment in listOf("at once", "after a restart")) {
                val now = if (moment == "at once") phone else Phone().start()
                assertEquals("$case, $moment", "dev-B", now.settings.deviceId())
                assertTrue("$case, $moment: location starts", startsLocation(now.settings))
                assertTrue("$case, $moment: the service may collect", now.settings.mayCollectSync(true, !now.settings.unlinkPendingSync()))
                assertTrue("$case, $moment: a message is checked", takesAMessage(now.settings))
            }
            Phone().start().remove()
        }
    }

    private companion object {
        const val FINAL_END = """{"error":"parental_consent_required","protectionEnded":true,"endKind":"final"}"""
    }
}
