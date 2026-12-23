package com.familyshield.agent.escape

import android.app.Application
import android.app.NotificationManager
import android.content.Intent
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.services.LocationService
import com.familyshield.agent.monitoring.MonitoringNotice
import com.familyshield.agent.monitoring.MonitoringNoticeWatch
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
        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            assertTrue(entry.agentSettings().savePairing(server.baseUrl, "test-jwt-219", TEST_DEVICE_ID, "test-child-219"))
        }
        SetupCompletionStore.markCompleted(app, TEST_DEVICE_ID)
        // The web filter and location stay off in every test here.
        app.stopService(Intent(app, LocationService::class.java))
        assertFalse("the web filter is off", VpnState.isEnabled(app))
        device.pressHome()
    }

    @After
    fun tearDown() {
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
        eventually("the notice is up") { notice() }
        assertNull(MonitoringNoticeWatch.offSinceMs(app))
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
        val channelPage = MonitoringNotice.settingsIntent(app).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
        app.startActivity(channelPage)
        val switch = eventually("the channel page has a switch") { device.findObject(By.pkg("com.android.settings").checkable(true)) }
        Log.i(TAG, "channel page: ${EscapeTestSupport.focusSummary(instrumentation)}")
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

        app.startActivity(
            Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, app.packageName)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
        )
        device.wait(Until.hasObject(By.pkg("com.android.settings")), 5_000L)
        device.waitForIdle()
        Log.i(TAG, "app page: ${EscapeTestSupport.focusSummary(instrumentation)}")
    }

    private companion object {
        const val TAG = "MonitoringNoticeTest"
        const val TEST_DEVICE_ID = "test-device-219"
    }
}
