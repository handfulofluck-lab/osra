package com.familyshield.agent.setup

import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.app.admin.DevicePolicyManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.PowerManager
import android.provider.Settings
import androidx.work.Configuration
import androidx.work.WorkManager
import androidx.work.impl.WorkManagerImpl
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.receivers.AccessibilityOffPolicy
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.security.GuardianAdminReceiver
import com.familyshield.agent.security.ParentPinStatus
import com.familyshield.agent.security.TamperAlertWorker
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.security.TamperScreen
import com.familyshield.agent.security.TamperScreenPolicy
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.setup.BatteryWayOutPolicy.Page
import com.familyshield.agent.setup.BatteryWayOutSteps.AdminOff
import com.familyshield.agent.ui.pairing.hintFirst
import java.util.concurrent.Executors
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeFalse
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** ADR-0098: the battery setting on a phone where Android greyed it out because Device admin is on. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class BatteryWayOutTest {

    private val context: Context = RuntimeEnvironment.getApplication()
    private val admin = DeviceAdminManager(context)
    private val wayOut = BatteryWayOut(context, admin)
    private val receiver = GuardianAdminReceiver()

    private var now = 1_000_000L
    private var busy = false
    private var pin = ParentPinStatus.SET

    @Before
    fun setUp() {
        // The jobs are stored and never run.
        WorkManagerImpl.setDelegate(
            WorkManagerImpl(context, Configuration.Builder().setExecutor { }.setTaskExecutor(Executors.newSingleThreadExecutor()).build()),
        )
        for (action in listOf(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) {
            val screen = ComponentName("com.android.settings", "com.android.settings.$action")
            shadowOf(context.packageManager).addActivityIfNotPresent(screen)
            shadowOf(context.packageManager).addIntentFilterForActivity(
                screen,
                IntentFilter(action).apply {
                    addCategory(Intent.CATEGORY_DEFAULT)
                    if (action == Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS) addDataScheme("package")
                },
            )
        }
        adminOn()
    }

    @After
    fun tearDown() = WorkManagerImpl.setDelegate(null)

    private fun steps(turnOnOnly: Boolean = false, listOpened: Boolean = false) =
        BatteryWayOutSteps(context, admin, turnOnOnly, listOpened, { busy }, { pin }, { now })

    private fun adminOn() {
        shadowOf(context.getSystemService(DevicePolicyManager::class.java)).setActiveAdmin(admin.adminComponent)
        receiver.onEnabled(context, Intent())
    }

    private fun setSetting(on: Boolean) =
        shadowOf(context.getSystemService(PowerManager::class.java)).setIgnoringBatteryOptimizations(context.packageName, on)

    private fun jobs(name: String) = WorkManager.getInstance(context).getWorkInfosForUniqueWork(name).get()
        .count { !it.state.isFinished }

    /** Only a build that can't ask the one-tap question has this problem. */
    private fun needsTheList() = assumeFalse(BatterySwitchPolicy.mayAskOneTap(context))

    // Mutant: offer it wherever the setting is off.
    @Test
    fun `offered only where Device admin alone keeps the switch away`() {
        val yes = BatteryWayOutPolicy.offered(false, false, BatterySwitchRoute.NONE, BatterySwitchRoute.LIST, false)
        assertTrue(yes)
        assertFalse(BatteryWayOutPolicy.offered(true, false, BatterySwitchRoute.NONE, BatterySwitchRoute.LIST, false))
        assertFalse(BatteryWayOutPolicy.offered(false, true, BatterySwitchRoute.NONE, BatterySwitchRoute.LIST, false))
        assertFalse(BatteryWayOutPolicy.offered(false, false, BatterySwitchRoute.NONE, BatterySwitchRoute.LIST, true))
        assertFalse(BatteryWayOutPolicy.offered(false, false, BatterySwitchRoute.NONE, BatterySwitchRoute.NONE, false))
        for (works in listOf(BatterySwitchRoute.LIST, BatterySwitchRoute.ONE_TAP)) {
            assertFalse(BatteryWayOutPolicy.offered(false, false, works, works, false))
        }
        assertEquals(!BatterySwitchPolicy.mayAskOneTap(context), wayOut.offered())
        setSetting(true)
        assertFalse(wayOut.offered())
    }

    // Mutants: keep the marker when Device admin is on; cancel no job; leave the 10-second window open.
    @Test
    fun `the three steps, and everything is as before`() {
        needsTheList()
        val steps = steps()
        assertEquals(Page.TURN_ADMIN_OFF, steps.page())
        steps.pinAccepted()
        assertEquals(AdminOff.DONE, steps.turnAdminOff())
        receiver.onDisabled(context, Intent())

        assertFalse(admin.isAdminActive())
        assertTrue(wayOut.leftOpen())
        assertFalse("not a removal by somebody else", TamperState.isAdminDisabledPending(context))
        assertEquals("the window opens nothing else", 0L, TamperState.sanctionedRemovalUntil(context))
        assertEquals(1, jobs(BatteryWayOutReportWorker.NOW))
        assertEquals(1, jobs(BatteryWayOutReportWorker.LATER))

        assertEquals(Page.OPEN_LIST, steps.page())
        steps.listOpened = true
        assertEquals(Page.STILL_OFF, steps.page())
        setSetting(true)
        assertEquals(Page.TURN_ADMIN_ON, steps.page())
        adminOn()
        assertEquals(Page.DONE, steps.page())
        assertFalse(wayOut.leftOpen())
        assertFalse(BatteryWayOut.isOpen(context))
        assertEquals(0, jobs(BatteryWayOutReportWorker.LATER))
    }

    // Mutant: call the removal "PIN verified": the server would mark the phone as gone.
    @Test
    fun `step 1 doesn't report OSRA as removed`() {
        needsTheList()
        val steps = steps()
        steps.pinAccepted()
        steps.turnAdminOff()
        assertFalse(TamperState.isSanctionedRemovalPinVerified(context))
        assertTrue(TamperState.sanctionedRemovalUntil(context) <= System.currentTimeMillis() + 10_000L)
    }

    // Mutants: keep the permission after the page was left; let it run longer; use it twice.
    @Test
    fun `the PIN allows step 1 once, for 2 minutes and only while the page stays open`() {
        needsTheList()
        val steps = steps()
        assertEquals(AdminOff.ASK_PIN, steps.turnAdminOff())

        steps.pinAccepted()
        steps.left()
        assertEquals(AdminOff.ASK_PIN, steps.turnAdminOff())

        steps.pinAccepted()
        now += BatteryWayOutPolicy.PERMISSION_MS
        assertEquals(AdminOff.ASK_PIN, steps.turnAdminOff())

        steps.pinAccepted()
        now += BatteryWayOutPolicy.PERMISSION_MS - 1
        busy = true
        assertEquals(AdminOff.CLOSE, steps.turnAdminOff())
        busy = false
        assertEquals("used up", AdminOff.ASK_PIN, steps.turnAdminOff())
        assertTrue(admin.isAdminActive())
        assertFalse(BatteryWayOut.isOpen(context))
    }

    // Mutants: open the pages with the PIN alone; keep them open for longer, after the setting is given, or with Device admin on.
    @Test
    fun `after step 1 the battery pages stay open for 2 minutes, and only until the setting is given`() {
        needsTheList()
        fun open() = BatteryWayOut.pagesOpen(context, now)
        fun step1() = steps().apply { pinAccepted(); assertFalse("the PIN alone", open()); assertEquals(AdminOff.DONE, turnAdminOff()) }
        assertFalse(open())
        val steps = step1()
        receiver.onDisabled(context, Intent())
        assertTrue(open())
        steps.left()
        steps.listOpened = true
        assertEquals(Page.STILL_OFF, steps.page())
        now += BatteryWayOutPolicy.PERMISSION_MS - 1
        assertTrue("the parent is in the list", open())
        now += 1
        assertFalse(open())

        adminOn()
        step1()
        receiver.onDisabled(context, Intent())
        setSetting(true)
        assertEquals(Page.TURN_ADMIN_ON, steps.page())
        assertFalse("nothing left to do there", open())

        setSetting(false)
        adminOn()
        step1()
        receiver.onDisabled(context, Intent())
        adminOn()
        assertFalse("Device admin is on again", open())

        step1()
        receiver.onDisabled(context, Intent())
        assertTrue(open())
        val service = Robolectric.buildService(AccessibilityMonitorService::class.java).get()
        val screen = AccessibilityMonitorService::class.java.getDeclaredField("screenStateReceiver").apply { isAccessible = true }
        (screen.get(service) as BroadcastReceiver).onReceive(context, Intent(Intent.ACTION_SCREEN_OFF))
        assertFalse("the screen went off", open())
    }

    // Mutants: come back at once; come back over Lock or SOS; wait for ever.
    @Test
    fun `the page comes back by itself once the setting is on, never over Lock, Ring or SOS`() = runBlocking<Unit> {
        val did = mutableListOf<String>()
        var looks = 0
        suspend fun wait(held: () -> Boolean, busy: Boolean = false): List<String> {
            did.clear()
            BatteryWayOutPolicy.comeBackByItself(
                held, { busy }, { did += "back" }, { did += "pages end" }, waitMs = 3 * BatteryWayOutPolicy.LOOK_MS, leaveMs = 300,
            )
            return did.toList()
        }
        assertEquals("a phone that doesn't let the app come to the front", listOf("back", "pages end"), wait({ ++looks == 3 }))
        assertEquals(3, looks)
        assertEquals("Lock, Ring or SOS", listOf("pages end"), wait({ true }, busy = true))
        assertEquals("not given", listOf("pages end"), wait({ false }))
        val job = launch(start = CoroutineStart.UNDISPATCHED) { wait({ true }) }
        withTimeout(5_000) { while ("back" !in did) delay(5) }
        job.cancelAndJoin()
        assertEquals("the page is back and ends them itself", listOf("back"), did)
    }

    // Mutants: drop `busy`, or accept a PIN state other than SET.
    @Test
    fun `Lock, a pause, Ring and SOS come first, and without a readable PIN there is no step 1`() {
        needsTheList()
        busy = true
        assertNull(steps().page())
        busy = false
        for (status in ParentPinStatus.values().filter { it != ParentPinStatus.SET }) {
            pin = status
            assertNull(status.name, steps().page())
            val open = steps().apply { pinAccepted() }
            assertEquals(status.name, AdminOff.CLOSE, open.turnAdminOff())
        }
        assertTrue(admin.isAdminActive())
    }

    // Mutant: take one of them out of `busy`.
    @Test
    fun `busy means Lock or a pause`() {
        assertFalse(BatteryWayOut.busy(context, internetPaused = false, consentPaused = false))
        assertTrue(BatteryWayOut.busy(context, internetPaused = true, consentPaused = false))
        assertTrue(BatteryWayOut.busy(context, internetPaused = false, consentPaused = true))
        LockState.set(context, "locked")
        assertTrue(BatteryWayOut.busy(context, internetPaused = false, consentPaused = false))
        LockState.clear(context)
    }

    // Mutant: keep the marker in memory only.
    @Test
    fun `left after step 1 - also a new start of the app knows it, and no PIN is asked for turning it on`() {
        needsTheList()
        steps().apply { pinAccepted() }.turnAdminOff()
        receiver.onDisabled(context, Intent())
        val afterRestart = BatteryWayOut(context, DeviceAdminManager(context))
        assertTrue(afterRestart.leftOpen())
        assertEquals("the declined sheet leads to the next step", Page.OPEN_LIST, steps(turnOnOnly = true).page())
        adminOn()
        assertFalse(afterRestart.leftOpen())
        assertNull("on again without the setting: later, not a new round", steps(turnOnOnly = true).page())
        assertNull(steps(listOpened = true).page())
    }

    // Mutant: also count a removal that has nothing to do with these steps.
    @Test
    fun `Device admin turned off elsewhere is still a tamper alert`() {
        TamperState.markSanctionedRemoval(context, 0L)
        context.getSystemService(DevicePolicyManager::class.java).removeActiveAdmin(admin.adminComponent)
        receiver.onDisabled(context, Intent())
        assertTrue(TamperState.isAdminDisabledPending(context))
        assertFalse(wayOut.leftOpen())
        assertEquals(0, jobs(BatteryWayOutReportWorker.NOW))
    }

    // Mutants: join the alerts of one hour; let the second cancel the first one's retry.
    @Test
    fun `each use of the PIN has its own alert`() {
        val type = TamperAlertWorker.TYPE_BATTERY_SETTING_OPENED
        fun key(at: Long) = TamperAlertWorker.dedupeKeyFor(type, "dev-1", null, "", "", at, 0L)
        assertEquals("dev-1|battery_setting_opened|5", key(5L))
        assertFalse(key(5L) == key(6L))
        assertNull(key(0L))
        fun name(at: Long) = TamperAlertWorker.uniqueWorkName(type, TamperAlertWorker.workNameInstant(type, at, 0L), "")
        assertFalse(name(5L) == name(6L))
        assertEquals("warning", TamperAlertWorker.severityFor(type))
        assertTrue(TamperAlertWorker.bodyFor(type, "", null).startsWith("The parent PIN was used"))

        val steps = steps()
        repeat(2) {
            steps.pinAccepted()
            Thread.sleep(2)
        }
        val alerts = WorkManager.getInstance(context).getWorkInfosByTag(TamperAlertWorker::class.java.name).get()
        assertEquals(2, alerts.count { !it.state.isFinished })
    }

    // Mutants: count across a restart; take the wall clock for the pause.
    @Test
    fun `the 10 minutes are counted on the running clock of the same start only`() {
        val raw = BatteryOpening(elapsedMs = 1_000L, bootCount = 7).encode()
        fun times(elapsed: Long, boot: Int?, wall: Long = 90_000L) = BatteryOpening.metadata(raw, 50_000L, elapsed, wall, boot)
        assertEquals(mapOf("openedAgoMs" to "30000", "eventAgoMs" to "40000"), times(31_000L, 7))
        assertEquals("restarted", mapOf("eventAgoMs" to "40000"), times(31_000L, 8))
        assertEquals("unknown start", mapOf("eventAgoMs" to "40000"), times(31_000L, null))
        assertEquals("date set back", mapOf("openedAgoMs" to "30000"), times(31_000L, 7, wall = 10_000L))
        assertEquals(emptyMap<String, String>(), BatteryOpening.metadata("", 0L, 5L, 5L, 7))
        val unknown = BatteryOpening(1_000L, -1).encode()
        assertFalse("openedAgoMs" in BatteryOpening.metadata(unknown, 50_000L, 31_000L, 90_000L, -1))
    }

    // Mutant: always, or never, say "Finish setup".
    @Test
    fun `the parent's alert names Finish setup only when the phone shows it`() {
        val type = TamperAlertWorker.TYPE_BATTERY_EXEMPTION_LOST
        assertEquals(mapOf("type" to type, "finishSetup" to "true"), TamperAlertWorker.metadataFor(type, TamperAlertWorker.FINISH_SETUP, ""))
        assertEquals(mapOf("type" to type), TamperAlertWorker.metadataFor(type, "", ""))
    }

    // Mutant: give the usual 2 minutes, in which Settings are open.
    @Test
    fun `this PIN opens no other protected screen`() {
        assertFalse(TamperGuardActivity.opensSettings(TamperGuardActivity.REASON_BATTERY))
        for (reason in listOf(TamperGuardActivity.REASON_SETTINGS, TamperGuardActivity.REASON_PARENT_SETTINGS, TamperGuardActivity.REASON_REMOVE)) {
            assertTrue(reason, TamperGuardActivity.opensSettings(reason))
        }
    }

    private fun adminOff() {
        val phone = context.getSystemService(DevicePolicyManager::class.java)
        while (admin.isAdminActive()) phone.removeActiveAdmin(admin.adminComponent)
    }

    // Mutant: say "done" whenever Device admin is on, or whenever the battery setting is on.
    @Test
    fun `done is said only when both are on, else the page names the one that is missing`() {
        needsTheList()
        fun shown(adminOn: Boolean, setting: Boolean): Page? {
            if (adminOn) adminOn() else adminOff()
            setSetting(setting)
            return steps().page()
        }
        assertEquals(Page.DONE, shown(adminOn = true, setting = true))
        assertEquals("Device admin is missing", Page.TURN_ADMIN_ON, shown(adminOn = false, setting = true))
        assertEquals("the battery setting is missing, and it needs all steps", Page.TURN_ADMIN_OFF, shown(adminOn = true, setting = false))
        assertEquals("both are missing: the battery setting comes first", Page.OPEN_LIST, shown(adminOn = false, setting = false))
        fun button(page: Page) = batteryWayOutCopy(context, page).grantButton
        assertEquals("Turn Device admin on", button(Page.TURN_ADMIN_ON))
        assertEquals("Turn Device admin off", button(Page.TURN_ADMIN_OFF))
        assertEquals("Open battery settings", button(Page.OPEN_LIST))
    }

    // Mutants: close the page, or keep saying "done".
    @Test
    fun `a setting that goes off under the last page is named, also after the list was open`() {
        needsTheList()
        val steps = steps(listOpened = true)
        setSetting(true)
        assertEquals(Page.DONE, steps.page())
        setSetting(false)
        assertEquals("a new round", Page.TURN_ADMIN_OFF, steps.page())
        assertEquals("and it stays", Page.TURN_ADMIN_OFF, steps.page())
        setSetting(true)
        assertEquals(Page.DONE, steps.page())
        adminOff()
        assertEquals(Page.TURN_ADMIN_ON, steps.page())
        setSetting(false)
        steps.listOpened = true
        assertEquals(Page.STILL_OFF, steps.page())
        adminOn()
        assertNull("Device admin on without the setting is still \"do this later\"", steps.page())
    }

    // Mutant: a phone that gives no answer counts as "on".
    @Test
    fun `without an answer about the battery setting nothing is said`() {
        val silent = object : android.content.ContextWrapper(context) {
            override fun getSystemService(name: String): Any? = if (name == Context.POWER_SERVICE) null else super.getSystemService(name)
        }
        assertNull(BatteryWayOutSteps(silent, admin, false, false, { busy }, { pin }, { now }).page())
    }

    // Mutants: look only when the page comes back; look while Android's question is open.
    @Test
    fun `while the page says that something is on, it looks again`() = runBlocking<Unit> {
        var page = Page.DONE
        var asking = false
        var looks = 0
        val looking = launch(start = CoroutineStart.UNDISPATCHED) {
            BatteryWayOutPolicy.lookWhilePageSaysOn({ page }, { asking }, lookMs = 5) { looks += 1 }
        }
        suspend fun looksNow(): Boolean {
            delay(20)
            val before = looks
            delay(60)
            return looks > before
        }
        assertTrue(looksNow())
        page = Page.TURN_ADMIN_ON
        assertTrue(looksNow())
        asking = true
        assertFalse(looksNow())
        asking = false
        page = Page.OPEN_LIST
        assertFalse(looksNow())
        looking.cancelAndJoin()
    }

    // Mutants: hide "still off" under the hint at large text; repeat the first explanation before the last step.
    @Test
    fun `each page says first what is new on it`() {
        fun copy(page: Page) = batteryWayOutCopy(context, page)
        assertTrue(hintFirst(copy(Page.OPEN_LIST), fontScale = 2f))
        assertFalse(hintFirst(copy(Page.STILL_OFF), fontScale = 2f))
        assertTrue(copy(Page.STILL_OFF).listHint != null)
        assertTrue(copy(Page.TURN_ADMIN_ON).whyOneSentence.startsWith("The battery setting is on."))
    }

    // Mutant: keep the old words on a phone with "Finish setup".
    @Test
    fun `the notice on the child's phone sends the child to a parent`() {
        val notices = shadowOf(context.getSystemService(NotificationManager::class.java))
        fun shown(finishSetup: Boolean): String {
            BatteryDropNotice.show(context, finishSetup)
            return notices.getNotification(BatteryDropNotice.NOTIFICATION_ID).extras.getString(Notification.EXTRA_TITLE).orEmpty()
        }
        assertEquals("OSRA Kids needs your parent", shown(finishSetup = true))
        assertEquals("Battery setting changed", shown(finishSetup = false))
    }

    // Mutants: guard the list while the setting is off (setup and step 2 need it), or never.
    @Test
    fun `the battery list asks for the PIN only while OSRA has the setting`() {
        fun screen(held: Set<TamperScreenPolicy.SpecialAccess>, text: String = "OSRA Kids") = TamperScreenPolicy.classify(
            packageName = "com.android.settings",
            texts = listOf("Battery optimization", text),
            agentLabel = "OSRA Kids",
            adminLabel = "OSRA",
            agentPackage = context.packageName,
            ourAdminActive = true,
            windowClass = "com.android.settings.Settings\$HighPowerApplicationsActivity",
            ourSpecialAccess = held,
        )
        val held = setOf(TamperScreenPolicy.SpecialAccess.BATTERY)
        assertEquals(TamperScreen.SPECIAL_ACCESS, screen(held))
        assertEquals(TamperScreen.NONE, screen(emptySet()))
        assertEquals("OSRA isn't seen on it", TamperScreen.SPECIAL_ACCESS, screen(held, "Clock"))
        assertEquals(TamperScreen.NONE, screen(emptySet(), "Clock"))
    }

    // Mutant: ask the phone again in the middle of a visit.
    @Test
    fun `a change while the list is open doesn't change what the visit began with`() {
        val battery = setOf(TamperScreenPolicy.SpecialAccess.BATTERY)
        fun next(before: Set<TamperScreenPolicy.SpecialAccess>?, now: Set<TamperScreenPolicy.SpecialAccess>) =
            AccessibilityOffPolicy.nextSpecialAccessLatch(before, "com.android.settings", "com.android.settings") { now }
        assertEquals("given on the list: nobody is thrown out", emptySet<Any>(), next(emptySet(), battery))
        assertEquals("taken back on the list", battery, next(battery, emptySet()))
        assertEquals("the next visit asks the phone", battery, next(null, battery))
    }
}
