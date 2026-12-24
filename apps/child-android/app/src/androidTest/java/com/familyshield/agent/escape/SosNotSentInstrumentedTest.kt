package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import androidx.work.WorkManager
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import com.familyshield.agent.sos.SosDeliveryProgress.Status
import com.familyshield.agent.sos.SosNotSentActivity
import com.familyshield.agent.sos.SosNotSentNotice
import com.familyshield.agent.sos.SosPendingStore
import com.familyshield.agent.sos.SosRetryWorker
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.atomic.AtomicBoolean
import java.util.regex.Pattern

/** #2030: what happens to an SOS, and to its words, after the child has left the SOS screen. */
@RunWith(AndroidJUnit4::class)
class SosNotSentInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app get() = instrumentation.targetContext.applicationContext as Application

    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private lateinit var entry: WorkerEntryPoint

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.ensureAccessibilityMonitorBound(instrumentation, app)
        EscapeTestSupport.clearLockAndDismiss(app)
        server = LocalRulesServer()
        entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
        runBlocking {
            assertTrue(
                entry.agentSettings().savePairing(
                    baseUrl = server.baseUrl, deviceJwt = "test-jwt-2030", deviceId = DEVICE_ID, childId = "test-child-2030",
                ),
            )
        }
        SetupCompletionStore.markCompleted(app, DEVICE_ID)
        SosNotSentNotice.clear(app)
    }

    @After
    fun tearDown() {
        SosNotSentNotice.clear(app)
        runCatching { EscapeTestSupport.clearLockAndDismiss(app) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        device.pressHome()
        device.wait(Until.gone(By.pkg(app.packageName)), 3_000L)
    }

    /** The first try is answered with 503, then the child presses "Close". Mutant: cancel the sending in `onDestroy`. */
    @Test
    fun sendingGoesOnAfterClose() {
        val alerts = server.alertPostCount
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        button(R.string.sos_button).click()
        server.alertsToShed.set(1)
        val before = alerts.get()
        assertTrue("the first try must reach the server", awaitTrue(15_000L) { alerts.get() > before })
        EscapeTestSupport.awaitActivityDestroyed(app, SosActivity::class.java) { button(R.string.sos_close).click() }
        assertTrue("another try must come after Close", awaitTrue(20_000L) { alerts.get() > before + 1 })
    }

    /** Mutant: leave a refusal to the queue, and the screen says for 10 more seconds that the phone keeps trying. */
    @Test
    fun aRefusalIsToldAtOnceAndLeavesNothingInTheQueue() {
        val old = waitingWork()
        val alerts = server.alertPostCount
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        button(R.string.sos_button).click()
        server.refuseAlerts.set(true)
        val before = alerts.get()
        assertTrue("the first try must reach the server", awaitTrue(15_000L) { alerts.get() > before })
        assertTrue("told within 2 seconds", device.wait(Until.hasObject(selector(R.string.sos_failed_body)), 2_000L) == true)
        assertTrue("nothing is left in the queue", awaitTrue(3_000L) { (waitingWork() - old).isEmpty() })
        assertTrue(SosPendingStore.pending(app).isEmpty())
        assertEquals("and it is not tried again", before + 1, alerts.get())
        assertFalse("the screen told it, so no notification", SosNotSentNotice.isWaiting(app))
        EscapeTestSupport.awaitActivityDestroyed(app, SosActivity::class.java) { button(R.string.sos_close).click() }
    }

    /** Mutants: open the words over Lock; drop them there; clear them as soon as they appear. */
    @Test
    fun wordsWaitForLockAndStayUntilTheChildClosesThem() {
        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
        SosNotSentNotice.show(app, Status.EXPIRED)
        // Lock can come back before Android has created the screen with the words. Then it is never destroyed either, so
        // the row watches for 5 seconds that the words do not open, and stops early once their screen is gone.
        val wordsShown = AtomicBoolean(false)
        val wordsGone = AtomicBoolean(false)
        val watch = object : SimpleActivityLifecycleCallbacks() {
            override fun onActivityResumed(activity: Activity) {
                if (activity is SosNotSentActivity) wordsShown.set(true)
            }

            override fun onActivityDestroyed(activity: Activity) {
                if (activity is SosNotSentActivity) wordsGone.set(true)
            }
        }
        app.registerActivityLifecycleCallbacks(watch)
        try {
            app.startActivity(SosNotSentActivity.intent(app, Status.EXPIRED))
            awaitTrue(5_000L) { wordsShown.get() || wordsGone.get() }
        } finally {
            app.unregisterActivityLifecycleCallbacks(watch)
        }
        assertFalse("the words never open over Lock", wordsShown.get())
        assertTrue("Lock stays in front", shows(R.string.lock_locked_title))
        assertTrue("and the words are not lost", SosNotSentNotice.isWaiting(app))

        EscapeTestSupport.awaitActivityResumed(app, SosNotSentActivity::class.java) {
            EscapeTestSupport.clearLockAndDismiss(app)
        }
        assertTrue("the words come when Lock ends", shows(R.string.sos_expired_body))

        device.pressHome()
        device.wait(Until.gone(By.pkg(app.packageName)), 5_000L)
        assertTrue("leaving the screen is not reading it", SosNotSentNotice.isWaiting(app))
        EscapeTestSupport.awaitActivityResumed(app, SosNotSentActivity::class.java) {
            app.startActivity(Intent(app, PairingActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        assertTrue("so they come again with the app", shows(R.string.sos_expired_body))
        EscapeTestSupport.awaitActivityDestroyed(app, SosNotSentActivity::class.java) { button(R.string.sos_close).click() }
        assertFalse("Close ends it", SosNotSentNotice.isWaiting(app))
    }

    @Test
    fun theSosButtonStartsTheCountdown() {
        SosNotSentNotice.show(app, Status.FAILED)
        EscapeTestSupport.awaitActivityResumed(app, SosNotSentActivity::class.java) {
            app.startActivity(SosNotSentActivity.intent(app, Status.FAILED))
        }
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) { button(R.string.sos_button).click() }
        assertTrue("the countdown runs, nothing is sent at once", shows(R.string.sos_stay_calm))
        button(R.string.sos_cancel).click()
        assertTrue(shows(R.string.sos_cancelled))
        assertFalse(SosNotSentNotice.isWaiting(app))
        EscapeTestSupport.awaitActivityDestroyed(app, SosActivity::class.java) { button(R.string.sos_close).click() }
    }

    /** WorkManager tags every request with the name of its worker. */
    private fun waitingWork() = WorkManager.getInstance(app).getWorkInfosByTag(SosRetryWorker::class.java.name).get()
        .filterNot { it.state.isFinished }.map { it.id }.toSet()

    private fun selector(text: Int) =
        By.pkg(app.packageName).text(Pattern.compile(Pattern.quote(app.getString(text)), Pattern.CASE_INSENSITIVE))

    private fun shows(text: Int): Boolean =
        device.wait(Until.hasObject(selector(text)), EscapeTestSupport.DEFAULT_TIMEOUT_MS) == true

    private fun button(text: Int) =
        device.wait(Until.findObject(selector(text)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
            .also { assertNotNull(app.getString(text), it) }

    private fun awaitTrue(timeoutMs: Long, done: () -> Boolean): Boolean {
        val end = System.nanoTime() + timeoutMs * 1_000_000
        while (System.nanoTime() < end) {
            if (done()) return true
            Thread.sleep(50)
        }
        return done()
    }

    private companion object {
        const val DEVICE_ID = "test-device-2030"
    }
}
