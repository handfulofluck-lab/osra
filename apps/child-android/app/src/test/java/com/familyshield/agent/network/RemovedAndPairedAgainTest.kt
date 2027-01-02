package com.familyshield.agent.network

import android.app.Application
import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.commands.CommandCompletionStore
import com.familyshield.agent.commands.CommandDispatcher
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.data.db.PendingScanDao
import com.familyshield.agent.data.db.PendingScanEntity
import com.familyshield.agent.recovery.ServiceRecoveryPolicy
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.services.PositionUploads
import com.familyshield.agent.security.AdminRemovedEvent
import com.familyshield.agent.security.AlertPairing
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.security.DirectAlertGate
import com.familyshield.agent.security.NoopSharedPreferences
import com.familyshield.agent.security.ParentPinStatus
import com.familyshield.agent.security.ParentPinStore
import com.familyshield.agent.security.PendingProtectionRemoved
import com.familyshield.agent.security.PinAttemptStorage
import com.familyshield.agent.security.PinAttemptStore
import com.familyshield.agent.security.PreSendGateDecision
import com.familyshield.agent.security.PriorPairingEvidenceStore
import com.familyshield.agent.security.ProtectionRemovedEventId
import com.familyshield.agent.security.SecureStore
import com.familyshield.agent.security.SecureStoreOpener
import com.familyshield.agent.security.SharedPrefsParentPinMarkerStore
import com.familyshield.agent.security.TamperAlertWorker
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.setup.AppInfoSharing
import com.familyshield.agent.setup.PairingClassifier
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.setup.pairedOrUnknown
import com.familyshield.agent.social.ScanQueuePolicy
import com.familyshield.agent.social.SocialScanQueue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.flow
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

    /** With [realClear] the removal clears every store of the pairing, as on a phone; [realSave] is the same for pairing. */
    private inner class Phone(realClear: Boolean = false, realSave: Boolean = false, appContext: Context = context) {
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
            context = appContext,
            secure = secure,
            pinAttempts = attempts,
            store = disk,
            markUpgradeMigrated = {},
            testAfterClearHook = { SharedPrefsParentPinMarkerStore(context).clearCommitted(); duringClear() }.takeUnless { realClear },
            testAfterSaveHook = {}.takeUnless { realSave },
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
        suspend fun start() = apply { settings.finishSavedPairing(); if (settings.unlinkPending()) unlinker.unlink() }

        suspend fun pair(id: String) = settings.savePairing("https://example.test", "jwt-$id", id, "child-$id", "hmac-$id")

        fun pinStatus(id: String) = pin.resolveStatus(id, setupCompletedOnce = false)
    }

    @Test
    fun `a receipt written between early clear and generation advance is removed`() {
        AccessibilityMonitorService.isRunning = true
        val phone = Phone()
        runBlocking { phone.pair("old-device") }
        val deviceAdmin = Mockito.mock(DeviceAdminManager::class.java)
        Mockito.`when`(deviceAdmin.lockNow()).thenReturn(true)
        val dispatcher = CommandDispatcher(
            context,
            Mockito.mock(RuleRepository::class.java),
            Mockito.mock(android.app.admin.DevicePolicyManager::class.java),
            Mockito.mock(ConsentState::class.java),
            deviceAdmin,
            Mockito.mock(ApiService::class.java) { Unit },
            phone.settings,
            Mockito.mock(ParentPinStore::class.java),
            Mockito.mock(PositionUploads::class.java),
        )
        val actionStarted = CountDownLatch(1)
        val finishAction = CountDownLatch(1)
        val gapStarted = CountDownLatch(1)
        val finishUnlink = CountDownLatch(1)
        phone.duringClear = {
            CommandCompletionStore.clear(context)
            gapStarted.countDown()
            finishUnlink.await(5, TimeUnit.SECONDS)
        }
        val pool = Executors.newFixedThreadPool(2)
        try {
            val executing = pool.submit<CommandDispatcher.DispatchAckStatus> {
                runBlocking {
                    actionStarted.countDown()
                    finishAction.await(5, TimeUnit.SECONDS)
                    dispatcher.dispatchAndAck("lock", emptyMap(), "lock-during-clear", issuedAtIso = "1970-01-01T00:00:01Z")
                }
            }
            val unlinking = pool.submit { runBlocking { phone.unlinker.unlink() } }
            check(actionStarted.await(5, TimeUnit.SECONDS))
            check(gapStarted.await(5, TimeUnit.SECONDS))
            finishAction.countDown()
            executing.get(5, TimeUnit.SECONDS)
            finishUnlink.countDown()
            unlinking.get(5, TimeUnit.SECONDS)

            val prefs = context.getSharedPreferences("osra_command_completion", Context.MODE_PRIVATE)
            assertTrue("stale receipt: ${prefs.all}", prefs.all.isEmpty())
        } finally {
            finishAction.countDown()
            finishUnlink.countDown()
            pool.shutdownNow()
            AccessibilityMonitorService.isRunning = false
        }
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

    /** In every [Phone] here `testAfterSaveHook` replaces what follows the last write of a pairing. */
    @Test
    fun `a pairing that was interrupted is finished at the next start`() = runBlocking {
        val first = Phone(realClear = true).start()
        assertTrue(first.pair("dev-A"))
        val earlierKey = first.settings.durableEnrollmentKey()!!
        first.settings.clearPairing()
        assertTrue(first.pair("dev-B"))
        val key = first.settings.durableEnrollmentKey()!!

        fun removal(device: String, enrollmentKey: String) = PendingProtectionRemoved(
            atMs = 1L, enrollmentKey = enrollmentKey, deviceId = device,
            eventId = ProtectionRemovedEventId.generate(),
        )
        val waiting = removal("dev-B", key)
        TamperState.setPendingProtectionRemoved(context, waiting)
        assertEquals("not finished yet", PreSendGateDecision.HOLD_RETRY, first.settings.confirmProtectionRemovedPreSend(waiting))

        val next = Phone(realClear = true).start()
        assertEquals("a removal of this pairing stays", waiting, TamperState.pendingProtectionRemoved(context))
        assertEquals("and may go out", PreSendGateDecision.ALLOW_SEND, next.settings.confirmProtectionRemovedPreSend(waiting))
        assertTrue(PriorPairingEvidenceStore.hasPriorPairing(context))

        next.settings.clearPairing()
        assertTrue(next.pair("dev-C"))
        TamperState.setPendingProtectionRemoved(context, removal("dev-A", earlierKey))
        Phone(realClear = true).start()
        assertNull("one of an earlier pairing goes", TamperState.pendingProtectionRemoved(context))
    }

    @Test
    fun `an app start never marks a phone that is not paired`() = runBlocking {
        val phone = Phone(realClear = true).start()
        assertTrue(phone.pair("dev-A"))
        phone.settings.clearPairing()
        Phone(realClear = true).start()
        assertFalse(PriorPairingEvidenceStore.hasPriorPairing(context))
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
        phone.unlinker.unlink()
        assertTrue("the page says it", phone.settings.removedFromFamily())
        assertEquals(1, notices)
        assertCleanNewPairing(phone)
        assertEquals("no second notice", 1, notices)
    }

    @Test
    fun `the secure store turns unreadable - the old PIN never comes back and nothing repeats`() = runBlocking {
        pairedWithPin()
        damaged = true
        val phone = Phone()
        phone.unlinker.unlink()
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
        Phone().unlinker.unlink()
        repeat(3) { Phone().start() }
        assertEquals(1, notices)
        keystoreBroken = false
        assertCleanNewPairing(Phone().start())
    }

    @Test
    fun `the admin stays on - no sentence, one notice, and the next pairing still starts clean`() = runBlocking {
        val phone = pairedWithPin()
        adminActive = true
        phone.unlinker.unlink()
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

    private fun answerNow(phone: Phone, agreed: Boolean) {
        val beforePairing = PairingClassifier.canStartSave(phone.settings.currentDecisionSnapshot())
        if (agreed) AppInfoSharing.agree(context, minutesToday = 12, beforePairing = beforePairing)
        else AppInfoSharing.decline(context, beforePairing = beforePairing)
    }

    private suspend fun setupPhone() = Phone(realSave = true).start().also { it.settings.classifyPairingState() }

    /** Android or a damaged file took the pairing; no removal ran, so nothing cleared the answer. */
    private suspend fun losePairing(settingsToo: Boolean) {
        context.getSharedPreferences("test_secure", Context.MODE_PRIVATE).edit().clear().commit()
        if (settingsToo) disk.updateData { emptyPreferences() }
    }

    /**
     * Mutants: `takeOverForPairing` keeps every answer, or runs after the credentials; `beforePairing` is always true
     * (the answer on the paired phone then lives on).
     */
    @Test
    fun `the pairing was lost without a removal - the next family is asked and nothing is sent before`() = runBlocking {
        for (agreed in listOf(true, false)) for (settingsToo in listOf(true, false)) for (inSetup in listOf(true, false)) {
            val case = "agreed=$agreed settingsToo=$settingsToo inSetup=$inSetup"
            val phone = setupPhone()
            if (inSetup) answerNow(phone, agreed)
            assertTrue(case, phone.pair("dev-A"))
            if (!inSetup) answerNow(phone, agreed)
            assertEquals(case, agreed, AppInfoSharing.isShared(context))

            losePairing(settingsToo)
            val next = setupPhone()
            var sharedWhenCredentialsLand: Boolean? = null
            next.settings.onBeforeFinalCommitForTesting = { sharedWhenCredentialsLand = AppInfoSharing.isShared(context) }
            assertTrue(case, next.pair("dev-B"))
            assertEquals("$case: before the phone counts as paired", false, sharedWhenCredentialsLand)
            assertEquals(case, AppInfoSharing.Choice.UNDECIDED, AppInfoSharing.choice(context))
            losePairing(settingsToo = true)
            AppInfoSharing.clear(context)
        }
    }

    /** Mutant: `takeOverForPairing` always clears; setup would ask twice. */
    @Test
    fun `the answer given in this setup stays, also after a restart`() = runBlocking {
        for (agreed in listOf(true, false)) {
            answerNow(setupPhone(), agreed)
            val phone = setupPhone()
            assertTrue(phone.pair("dev-A"))
            val expected = if (agreed) AppInfoSharing.Choice.AGREED else AppInfoSharing.Choice.DECLINED
            assertEquals(expected, AppInfoSharing.choice(context))
            assertEquals(agreed, Phone().start().settings.appInfoShared())
            losePairing(settingsToo = true)
            AppInfoSharing.clear(context)
        }
    }

    /** Mutant: a second Agree returns early although the first one belonged to the lost pairing. */
    @Test
    fun `a new yes in the new setup counts, although an old one is still there`() = runBlocking {
        val old = setupPhone()
        assertTrue(old.pair("dev-A"))
        answerNow(old, agreed = true)
        losePairing(settingsToo = true)
        val next = setupPhone()
        answerNow(next, agreed = true)
        assertTrue(next.pair("dev-B"))
        assertTrue(AppInfoSharing.isShared(context))
    }

    /** Mutants: `pairingNotStored` does nothing (asked twice), or brings back an answer that was dropped. */
    @Test
    fun `when nothing could be stored the answer of this setup waits for the next try`() {
        AppInfoSharing.agree(context, minutesToday = 12, beforePairing = true)
        repeat(3) {
            assertTrue(AppInfoSharing.takeOverForPairing(context))
            AppInfoSharing.pairingNotStored(context)
        }
        assertTrue(AppInfoSharing.takeOverForPairing(context))
        assertTrue("asked once", AppInfoSharing.isShared(context))

        assertTrue("used up by the pairing before", AppInfoSharing.takeOverForPairing(context))
        AppInfoSharing.pairingNotStored(context)
        assertTrue(AppInfoSharing.takeOverForPairing(context))
        assertFalse(AppInfoSharing.isShared(context))
    }

    /** The first write to the file with the answer fails, every later one works. */
    private fun firstAnswerWriteFails() = object : ContextWrapper(context) {
        private var failed = false
        override fun getApplicationContext(): Context = this
        override fun getSharedPreferences(name: String, mode: Int): SharedPreferences {
            val file = super.getSharedPreferences(name, mode)
            if (name != "osra_app_info_sharing") return file
            return object : SharedPreferences by file {
                override fun edit(): SharedPreferences.Editor =
                    if (failed) file.edit()
                    else Mockito.mock(SharedPreferences.Editor::class.java, Mockito.RETURNS_SELF).also { failed = true }
            }
        }
    }

    /**
     * Antigravity on #2315. Mutants: pair although the old answer could not be dropped (first half); then call
     * `pairingNotStored`, which marks the old answer as given in this setup (second half).
     */
    @Test
    fun `the old answer could not be dropped - no pairing, and the next try still drops it`() = runBlocking {
        val old = setupPhone()
        assertTrue(old.pair("dev-A"))
        answerNow(old, agreed = true)
        losePairing(settingsToo = true)

        val stuck = Phone(realSave = true, appContext = firstAnswerWriteFails()).start()
        stuck.settings.classifyPairingState()
        assertFalse("not paired under the old yes", stuck.pair("dev-B"))
        assertFalse(stuck.settings.isSignAndUploadAllowed())

        assertTrue("the next try works", setupPhone().pair("dev-B"))
        assertEquals(AppInfoSharing.Choice.UNDECIDED, AppInfoSharing.choice(context))
    }

    /** An answer while the phone can't tell whether it is paired works for now and is not carried on. */
    @Test
    fun `an answer on a phone that cannot tell its pairing is not carried into the next one`() = runBlocking {
        val fresh = Phone(realSave = true)
        answerNow(fresh, agreed = true)
        assertTrue(AppInfoSharing.isShared(context))
        assertTrue(fresh.start().pair("dev-A"))
        assertEquals(AppInfoSharing.Choice.UNDECIDED, AppInfoSharing.choice(context))
    }

    @Test
    fun `an open battery warning goes with the removal and with the next pairing`() = runBlocking {
        val none = com.familyshield.agent.setup.BatteryEpisode()
        val phone = Phone().start()
        assertTrue(phone.pair("dev-A"))
        assertEquals(true, phone.settings.classifyPairingState().pairedOrUnknown())
        phone.settings.saveBatteryEpisode(startedAtMs = 900L, alertDelivered = true)
        phone.settings.clearPairing()
        assertEquals("the removal clears it", none, phone.settings.batteryEpisode())

        phone.settings.saveBatteryEpisode(startedAtMs = 950L, alertDelivered = true)
        assertTrue(phone.pair("dev-B"))
        assertEquals("the next pairing clears what was left", none, phone.settings.batteryEpisode())
        phone.settings.markBatteryAlertDelivered(900L)
        assertEquals("a late delivery of the old pairing changes nothing", none, phone.settings.batteryEpisode())
    }

    @Test
    fun `an alert sent straight away does not cross into the next pairing`() = runBlocking {
        val phone = Phone(realSave = true).start()
        assertTrue(phone.pair("dev-A"))
        val pairing = AlertPairing.of(context)
        suspend fun target(origin: AlertPairing.Origin) = DirectAlertGate(pairing, origin).target(
            decision = { phone.settings.classifyPairingState() },
            childId = { phone.settings.childId() },
            deviceId = { phone.settings.deviceId() },
        )
        val raised = pairing.originOf(phone.settings.deviceIdSync())
        assertEquals("child-dev-A", target(raised)?.childId)
        phone.settings.clearPairing()
        assertNull("nothing goes after the removal", target(raised))
        assertTrue(phone.pair("dev-B"))
        assertNull("nor in the next pairing", target(raised))
        assertEquals("child-dev-B", target(pairing.originOf(phone.settings.deviceIdSync()))?.childId)
    }

    /** The real direct send of a removed admin; only the request is ours. */
    private inner class AdminAlerts(val phone: Phone) {
        val posts = ArrayList<String>()
        var duringPost: suspend () -> Unit = {}

        fun removed(atMs: Long) = AlertPairing.of(context).originOf(phone.settings.deviceIdSync())
            .let { AdminRemovedEvent(atMs, it.deviceId, it.tag) }.also { TamperState.noteAdminRemoved(context, it) }

        suspend fun send(event: AdminRemovedEvent) = TamperAlertWorker.sendAdminRemoved(context, event, phone.settings) {
            posts += "${it.childId} ${it.dedupeKey}"
            duringPost()
        }

        suspend fun pair(id: String) {
            assertTrue(phone.pair(id))
            SetupCompletionStore.markCompleted(context, id)
        }
    }

    private fun pendingAt(): Long? = TamperState.pendingAdminRemoved(context, nowMs = 99L)?.atMs

    // Mutant: look the pairing of the event up when it is sent, and take today's when the note is gone or another one.
    @Test
    fun `a late removed-admin event of the last pairing never posts in the next one`() = runBlocking {
        val changes = mapOf<String, (AdminAlerts) -> Unit>(
            "the note is still there" to {},
            "the note was cleared" to { TamperState.forgetAdminRemoved(context) },
            "a newer event took its place" to { it.removed(6L) },
        )
        for ((label, change) in changes) {
            val alerts = AdminAlerts(Phone(realSave = true).start())
            alerts.pair("dev-A")
            val event = alerts.removed(5L)
            alerts.phone.settings.clearPairing()
            alerts.pair("dev-B")
            change(alerts)
            val before = pendingAt()
            assertFalse(label, alerts.send(event))
            assertEquals(label, emptyList<String>(), alerts.posts)
            assertEquals("$label: marks", emptySet<String>(), TamperState.postedTamperAlertKeys(context))
            assertEquals("$label: still to be sent", before, pendingAt())

            val own = alerts.removed(7L)
            assertTrue("$label: an event of this pairing goes out", alerts.send(own))
            assertEquals(label, listOf("child-dev-B dev-B|device_admin_removed|7"), alerts.posts)
            assertNull(label, pendingAt())
            alerts.phone.settings.clearPairing()
            TamperState.forgetAdminRemoved(context)
            context.getSharedPreferences("osra_tamper_state", Context.MODE_PRIVATE).edit().clear().commit()
        }
    }

    // Mutant: clear "still to be sent" without asking which event has ended.
    @Test
    fun `an alert that ends late leaves a newer removed-admin event to be sent`() = runBlocking {
        val alerts = AdminAlerts(Phone(realSave = true).start())
        alerts.pair("dev-A")
        val first = alerts.removed(5L)
        alerts.duringPost = { alerts.duringPost = {}; alerts.removed(6L) }
        assertTrue(alerts.send(first))
        assertEquals("the newer one is still to be sent", 6L, pendingAt())
        assertFalse("a repeat of the first is not posted again", alerts.send(first))
        assertEquals(6L, pendingAt())
        assertTrue(alerts.send(TamperState.pendingAdminRemoved(context)!!))
        assertNull(pendingAt())
        assertEquals(listOf(5, 6).map { "child-dev-A dev-A|device_admin_removed|$it" }, alerts.posts)
    }

    // Mutants: compare only the time; leave out the device id; leave out the tag.
    @Test
    fun `an event with the same time but another origin is not ended with it`() {
        val ended = AdminRemovedEvent(5L, "dev-A", "first")
        for (other in listOf(ended.copy(atMs = 6L), ended.copy(originDeviceId = "dev-B"), ended.copy(originTag = "second"), AdminRemovedEvent(5L, null, null))) {
            TamperState.noteAdminRemoved(context, other)
            TamperState.adminRemovedDone(context, ended)
            assertEquals("still to be sent", other, TamperState.pendingAdminRemoved(context))
            TamperState.adminRemovedDone(context, other)
            assertNull("its own end", TamperState.pendingAdminRemoved(context))
        }
    }

    @Test
    fun `an event read after a restart is the one that was written down, with its pairing`() = runBlocking {
        val alerts = AdminAlerts(Phone(realSave = true).start())
        alerts.pair("dev-A")
        val event = alerts.removed(5L)
        assertEquals(event, TamperState.pendingAdminRemoved(context))
        assertEquals("a drop without a notice is this event", event, TamperState.adminRemovedOr(context, event.copy(atMs = 8L)))
        alerts.phone.settings.clearPairing()
        alerts.pair("dev-B")
        assertEquals("a new pairing doesn't change it", event, TamperState.pendingAdminRemoved(context))
        assertFalse(alerts.send(TamperState.pendingAdminRemoved(context)!!))
        assertEquals(emptyList<String>(), alerts.posts)
    }

    /** Written by a version that kept no pairing with it, first with a time and then without. */
    @Test
    fun `a note of an earlier version is sent in its own pairing only`() = runBlocking {
        val prefs = context.getSharedPreferences("osra_tamper_state", Context.MODE_PRIVATE)
        for (atMs in listOf(5L, 0L)) {
            val alerts = AdminAlerts(Phone(realSave = true).start())
            // As after an update: paired, and nothing written down about the round.
            alerts.pair("dev-A")
            for (name in listOf(AlertPairing.MARK, AlertPairing.COPY)) java.io.File(context.filesDir, name).delete()
            prefs.edit().clear().putLong("admin_disabled_at_ms", atMs).putBoolean("admin_disabled_pending", true).commit()
            val event = TamperState.pendingAdminRemoved(context, nowMs = 40L)!!
            assertEquals(AdminRemovedEvent(if (atMs > 0L) atMs else 40L, null, null), event)
            assertEquals("the same event the next time", event, TamperState.pendingAdminRemoved(context, nowMs = 41L))
            assertTrue(alerts.send(event))
            assertEquals(1, alerts.posts.size)
            assertNull(pendingAt())
            alerts.phone.settings.clearPairing()
            alerts.pair("dev-B")
            prefs.edit().clear().commit()
            assertFalse("not in the next pairing", alerts.send(event))
            assertEquals(1, alerts.posts.size)
            alerts.phone.settings.clearPairing()
        }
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
            phone.unlinker.unlink()
            assertNull("the removal is through", Phone().settings.deviceId())
            assertEquals("$answer, then removed", AppInfoSharing.Choice.UNDECIDED, AppInfoSharing.choice(context))

            assertTrue(Phone(realClear = true).start().pair("dev-B"))
            assertEquals("asked again after pairing", AppInfoSharing.Choice.UNDECIDED, AppInfoSharing.choice(context))
            assertFalse("nothing is sent before the new yes", AppInfoSharing.isShared(context))
            Phone(realClear = true).start().unlinker.unlink()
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
        phone.settings.saveProtectionEnd("FINAL")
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
        next.unlinker.unlink()
        assertTrue("the server's next two answers remove it properly", next.settings.removedFromFamily())
        assertEquals(1, notices)
    }

    /** What a flagged message needs to reach the server: the real queue takes it in. */
    private suspend fun takesAMessage(settings: AgentSettings): Boolean {
        val stored = mutableListOf<PendingScanEntity>()
        val dao = object : PendingScanDao by Mockito.mock(PendingScanDao::class.java) {
            override suspend fun insert(scan: PendingScanEntity): Long { stored += scan; return stored.size.toLong() }
            override suspend fun insertAndMakeRoom(scan: PendingScanEntity, occurrenceId: String?, committedAtMs: Long, max: Int) =
                insert(scan) to 0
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
            phone.unlinker.unlink()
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
            Phone().start().unlinker.unlink()
        }
    }

    private companion object {
        const val FINAL_END = """{"error":"parental_consent_required","protectionEnded":true,"endKind":"final"}"""
    }
}
