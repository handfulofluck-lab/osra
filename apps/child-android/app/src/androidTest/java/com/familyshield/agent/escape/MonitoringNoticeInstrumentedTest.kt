package com.familyshield.agent.escape

import android.app.Application
import android.app.NotificationManager
import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.security.TamperGuardActivity
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.services.LocationService
import com.familyshield.agent.monitoring.MonitoringNotice
import com.familyshield.agent.monitoring.MonitoringNoticeWatch
import com.familyshield.agent.monitoring.WhatOsraChecksActivity
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.vpn.VpnState
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * osra-security#219 on the emulator: the notice stays without location and the web filter, comes back after it is
 * swiped away, and blocking its channel in Android's settings is noticed at once and undone the same way.
 *
 * Mutants: tie the notice to the location service or the web filter -> the first test fails. Drop the delete intent
 * -> the second. Drop the channel broadcast from the manifest, or read only the app-wide switch -> the third.
 */
@RunWith(AndroidJUnit4::class)
class MonitoringNoticeInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val targetContext = instrumentation.targetContext
    private val app: Application
        get() = targetContext.applicationContext as Application
    private val manager: NotificationManager
        get() = targetContext.getSystemService(NotificationManager::class.java)

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.runShell(instrumentation, "pm grant ${targetContext.packageName} android.permission.POST_NOTIFICATIONS")
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, targetContext)
        EscapeTestSupport.clearLockAndDismiss(targetContext)
        EscapeTestSupport.seedParentCode(targetContext)
        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            assertTrue(entry.agentSettings().savePairing(server.baseUrl, "test-jwt-219", TEST_DEVICE_ID, "test-child-219", "test-hmac"))
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        // A paired phone with no rules blocks Android's settings too. This rule set blocks nothing.
        assertNotNull("rules load from LocalRulesServer", runBlocking { entry.ruleRepository().refresh() })
        // The web filter and location stay off in every test here.
        app.stopService(Intent(app, LocationService::class.java))
        assertFalse("the web filter is off", VpnState.isEnabled(app))
        device.pressHome()
    }

    @After
    fun tearDown() {
        runCatching { EscapeTestSupport.clearLockAndDismiss(targetContext) }
        // A test that stopped halfway must not leave the channel off for the next class.
        runCatching { if (!MonitoringNotice.canShow(app)) setChannel(on = true) }
        runCatching { EscapeTestSupport.clearParentCodeAndGrace(targetContext) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        device.pressHome()
        device.waitForIdle()
    }

    private fun notice() = manager.activeNotifications.firstOrNull { it.id == MonitoringNotice.NOTIFICATION_ID }

    private fun <T> eventually(what: String, read: () -> T?): T {
        val end = System.currentTimeMillis() + EscapeTestSupport.DEFAULT_TIMEOUT_MS
        while (System.currentTimeMillis() < end) {
            read()?.let { return it }
            device.waitForIdle(250)
        }
        throw AssertionError("$what (in front: ${EscapeTestSupport.focusSummary(instrumentation)})")
    }

    @Test
    fun noticeIsUpWithLocationAndWebFilterOff() {
        assertTrue(MonitoringNoticeWatch.check(app, "test"))
        val shown = eventually("the notice is up") { notice() }
        assertNull(MonitoringNoticeWatch.offSinceMs(app))
        val page = EscapeTestSupport.awaitActivityResumed(app, WhatOsraChecksActivity::class.java) {
            shown.notification.contentIntent.send()
        }
        eventually("a tap shows what OSRA checks") { device.findObject(By.text(targetContext.getString(R.string.c05_checks_title))) }
        instrumentation.runOnMainSync { page.finish() }
    }

    @Test
    fun noticeComesBackAfterASwipe() {
        MonitoringNoticeWatch.check(app, "test")
        val shown = eventually("the notice is up") { notice() }
        val swipedAway = shown.notification.deleteIntent
        assertNotNull("a swipe is reported", swipedAway)
        manager.cancel(MonitoringNotice.NOTIFICATION_ID)
        eventually("the notice is gone") { if (notice() == null) true else null }
        swipedAway.send()
        eventually("the notice is back") { notice() }
    }

    @Test
    fun blockedChannelIsNoticedAndTheChildCanTurnItBackOn() {
        MonitoringNoticeWatch.check(app, "test")
        eventually("the notice is up") { notice() }
        TamperState.grantGrace(app, System.currentTimeMillis() + 120_000L) // the parent's code was entered
        app.startActivity(channelPage())
        val switch = eventually("the channel page has a switch") { device.findObject(By.pkg("com.android.settings").checkable(true)) }
        assertTrue(switch.isChecked)
        switch.click()

        val title = targetContext.getString(R.string.notifications_off_title)
        eventually("the child sees the screen without opening OSRA") { device.findObject(By.text(title)) }
        val since = MonitoringNoticeWatch.offSinceMs(app)
        assertNotNull("the start time is kept", since)
        assertFalse(MonitoringNotice.canShow(app))

        device.findObject(By.text(targetContext.getString(R.string.c05_grant_notifications_button))).click()
        val again = eventually("the button opens the setting") {
            device.findObject(By.pkg("com.android.settings").checkable(true))?.takeIf { !it.isChecked }
        }
        assertEquals("a second look keeps the first time", since, MonitoringNoticeWatch.offSinceMs(app))
        again.click()
        eventually("the notice is back") { notice() }
        eventually("the loss is closed") { if (MonitoringNoticeWatch.offSinceMs(app) == null) true else null }
    }

    /** Android 14 opens the channel page in its shared `SubSettings` host, so the guard must know it by its text. */
    @Test
    fun bothNotificationPagesAskForTheParentCode() {
        MonitoringNoticeWatch.check(app, "test")
        eventually("the notice is up") { notice() }
        for ((page, name) in listOf(channelPage() to "the channel page", appPage() to "the app's notification page")) {
            TamperState.grantGrace(app, System.currentTimeMillis() + 60_000L)
            app.startActivity(page)
            eventually("$name opens for the parent") { device.findObject(By.pkg("com.android.settings").checkable(true)) }
            device.pressHome()
            device.wait(Until.gone(By.pkg("com.android.settings")), 5_000L)
            TamperState.grantGrace(app, 0L)
            val gate = try {
                EscapeTestSupport.awaitActivityResumed(app, TamperGuardActivity::class.java) { app.startActivity(page) }
            } catch (e: AssertionError) {
                val seen = device.findObjects(By.pkg("com.android.settings")).mapNotNull { runCatching { it.text }.getOrNull() }
                throw AssertionError("$name did not ask for the parent code (${EscapeTestSupport.focusSummary(instrumentation)}, text: $seen)", e)
            }
            instrumentation.runOnMainSync { gate.finish() }
            device.pressHome()
            device.waitForIdle()
        }
    }

    /**
     * Ahmed's cases on osra-security#219, with the setting changed on Android's own page: turned off later, then turned
     * back on. In both, limits, lock, the emergency call and SOS work, and the parent hears of the loss once.
     *
     * The other three cases end the app's process, so they run in `NoticeOffPhasesInstrumentedTest`.
     *
     * Mutants: hold back any alert, block or lock while `MonitoringNotice.canShow` is false -> the first round fails.
     */
    @Test
    fun everythingWorksWhileTheNoticeIsOffAndAfterItIsBack() {
        MonitoringNoticeWatch.check(app, "test")
        eventually("the notice is up") { notice() }
        setChannel(on = false)
        eventually("the loss is noticed") { MonitoringNoticeWatch.offSinceMs(app) }
        eventually("the parent is told") { lossAlerts().firstOrNull() }
        protections().allWork("notice off", rulesVersion = 21)

        setChannel(on = true)
        eventually("the loss is closed") { if (MonitoringNoticeWatch.offSinceMs(app) == null) true else null }
        protections().allWork("notice back", rulesVersion = 31)
        assertEquals("one loss, one alert", 1, lossAlerts().size)
    }

    private fun protections() = ProtectionChecks(app, device, server, entry)

    private fun lossAlerts() = server.alertBodies.filter { it.contains("notifications_off") }

    /** On Android's channel page, as the parent with the code would. */
    private fun setChannel(on: Boolean) {
        TamperState.grantGrace(app, System.currentTimeMillis() + 120_000L)
        app.startActivity(channelPage())
        eventually("the channel page has a switch") {
            device.findObject(By.pkg("com.android.settings").checkable(true))?.takeIf { it.isChecked != on }
        }.click()
        eventually("the channel is ${if (on) "on" else "off"}") { if (MonitoringNotice.canShow(app) == on) true else null }
        TamperState.grantGrace(app, 0L)
        device.pressHome()
        device.waitForIdle()
    }

    private fun channelPage() = Intent(android.provider.Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
        .putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, app.packageName)
        .putExtra(android.provider.Settings.EXTRA_CHANNEL_ID, MonitoringNotice.CHANNEL)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)

    private fun appPage() = Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS)
        .putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, app.packageName)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)

    private companion object {
        const val TEST_DEVICE_ID = "test-device-219"
    }
}
