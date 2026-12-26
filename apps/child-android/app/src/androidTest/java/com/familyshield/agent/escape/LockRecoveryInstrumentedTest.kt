package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.BySelector
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.recovery.ServiceRecovery
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import dagger.hilt.android.EntryPointAccessors
import java.util.regex.Pattern
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Background recovery uses the same exceptions for Lock as the accessibility service. */
@RunWith(AndroidJUnit4::class)
class LockRecoveryInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app: Application
        get() = instrumentation.targetContext.applicationContext as Application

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
            assertTrue(entry.agentSettings().savePairing(server.baseUrl, "test-jwt-recovery", DEVICE_ID, CHILD_ID))
        }
        SetupCompletionStore.markCompleted(app, DEVICE_ID)
        server.rulesJsonBody = """{"id":"rules-recovery","rulesVersion":1,"childId":"$CHILD_ID",""" +
            """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},"appRules":[]}"""
        assertEquals(1, runBlocking { entry.ruleRepository().refresh() }?.rulesVersion)

        device.pressHome()
        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
    }

    @After
    fun tearDown() {
        runCatching {
            app.startActivity(
                Intent(app, SosActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(SosActivity.EXTRA_DISMISS, true),
            )
        }
        runCatching { EscapeTestSupport.clearLockAndDismiss(app) }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        runCatching { server.close() }
        device.pressHome()
        device.wait(Until.gone(By.pkg(app.packageName)), 3_000L)
    }

    /** Recovery runs after SOS has opened and before the button is tapped: it stays in front and works. */
    @Test
    fun recoveryKeepsTheSosButtonInFront() {
        openSos()
        runRecovery()

        assertFalse(inFront("lock over SOS before the tap"), lockComesBack())
        tap(R.string.sos_button)
        assertTrue(inFront("the SOS arrives"), eventually { sosKeys().isNotEmpty() })
    }

    /** The countdown stays visible and the SOS arrives. A resend carries the same key, so one key is one SOS. */
    @Test
    fun recoveryKeepsTheSosCountdownInFront() {
        openSos()
        startCountdown()
        runRecovery()

        val covered = lockComesBack()
        val sent = eventually { sosKeys().isNotEmpty() }
        assertTrue(inFront("lock over SOS=$covered, SOS arrived=$sent"), !covered && sent)
        assertNotNull(inFront("the child sees that it was sent"), device.wait(Until.findObject(text(R.string.sos_sent_title)), 5_000L))
        assertEquals("one SOS", 1, sosKeys().toSet().size)
    }

    /** The count above is worth something only if an SOS without a key can't pass it. */
    @Test
    fun anSosWithoutAKeyFailsTheCount() {
        assertEquals(listOf("a", "a"), keysOf(listOf(SOS_A, SOS_A, """{"category":"other"}""")))
        for (bad in listOf("""{"category":"sos"}""", """{"category":"sos","dedupeKey":" "}""", """{"category":"sos","dedupeKey":null}""")) {
            assertTrue(bad, runCatching { keysOf(listOf(SOS_A, bad)) }.exceptionOrNull() is AssertionError)
        }
    }

    /** The SOS goes out although the child switches the screen off, and nothing of ours lights it up again. */
    @Test
    fun theSosArrivesWithADarkScreen() = staysDark { startCountdown() }

    /** The same when the screen goes dark right after the countdown. */
    @Test
    fun theScreenStaysDarkRightAfterTheCountdown() = staysDark {
        startCountdown()
        assertTrue("the countdown ends", device.wait(Until.gone(text(R.string.sos_cancel)), 7_000L) == true)
    }

    private fun staysDark(until: () -> Unit) {
        openSos()
        until()
        device.sleep()
        try {
            assertTrue("the screen is dark", eventually { !device.isScreenOn })
            val darkSince = SystemClock.elapsedRealtime()
            runRecovery()
            // Longer than everything that looks again after SOS was tapped or counted.
            var lit = false
            while (SystemClock.elapsedRealtime() - darkSince < 13_000L) {
                lit = lit || device.isScreenOn
                SystemClock.sleep(100)
            }
            assertTrue("the SOS arrives", sosKeys().isNotEmpty())
            assertFalse("the screen stayed dark", lit)
        } finally {
            device.wakeUp()
            EscapeTestSupport.runShell(instrumentation, "wm dismiss-keyguard")
        }
        assertEquals("one SOS", 1, sosKeys().toSet().size)
        // Nothing is lost: SOS is still in front, and when the child leaves it, Lock is back.
        assertTrue("SOS is still in front", device.wait(Until.hasObject(text(R.string.sos_sent_title)), 4_000L) == true)
        device.pressHome()
        assertTrue("Lock is back", device.wait(Until.hasObject(text(R.string.lock_locked_title)), 4_000L) == true)
    }

    /** SOS covered for 40 seconds: Lock is back, SOS opens again at once, and the first SOS is not sent again. */
    @Test
    fun sosOpensAgainAfterItWasCovered() {
        openSos()
        startCountdown()
        // Left within two seconds of the tap, SOS would be opened once more. Here the child leaves it for good.
        SystemClock.sleep(2_500L)
        device.pressHome()
        val coveredAt = System.currentTimeMillis()
        assertTrue("the SOS arrives", eventually { sosKeys().isNotEmpty() })
        assertTrue(inFront("lock over the covered SOS"), eventually { LockActivity.isShowing })
        while (System.currentTimeMillis() - coveredAt < 40_000L) device.waitForIdle(250)
        runRecovery()
        assertEquals("one SOS", 1, sosKeys().toSet().size)

        openSos()
        // Opening SOS again starts a new countdown; cancelled, it sends nothing.
        tap(R.string.sos_cancel)
        assertNotNull(inFront("cancelled"), device.wait(Until.findObject(text(R.string.sos_cancelled)), 4_000L))
        assertFalse(inFront("lock over SOS"), lockComesBack())
        assertEquals("one SOS", 1, sosKeys().toSet().size)
    }

    /** Cancel can still be tapped, and then nothing is sent. */
    @Test
    fun recoveryLeavesCancelWithinReach() {
        openSos()
        startCountdown()
        runRecovery()

        tap(R.string.sos_cancel)
        assertNotNull(inFront("cancelled"), device.wait(Until.findObject(text(R.string.sos_cancelled)), 4_000L))
        assertFalse(inFront("lock over the cancelled SOS"), lockComesBack())
        assertEquals(emptyList<String>(), sosKeys())
    }

    /** SOS holds Lock back only while it is open. */
    @Test
    fun lockIsBackWhenSosIsClosed() {
        openSos()
        runRecovery()
        assertFalse(inFront("lock over the open SOS"), lockComesBack())

        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) { tap(R.string.sos_close) }
        assertTrue(inFront("lock after SOS"), lockComesBack())
    }

    /** The emergency control of Lock opens the phone's dialer, and it stays in front. */
    @Test
    fun recoveryKeepsTheEmergencyDialerInFront() = dialerStaysInFront()

    /** The same without our service, where Lock itself has to remember that it opened the dialer. */
    @Test
    fun recoveryKeepsTheEmergencyDialerInFrontWithoutTheService() {
        stopService()
        dialerStaysInFront()
    }

    /** Without our service recovery is what brings Lock back, so it still has to. */
    @Test
    fun recoveryBringsLockBackWithoutTheService() {
        stopService()
        device.pressHome()
        assertTrue("home is in front", device.wait(Until.gone(By.pkg(app.packageName)), EscapeTestSupport.DEFAULT_TIMEOUT_MS))

        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) { runRecovery() }
        assertTrue(inFront("lock"), lockComesBack())
    }

    private fun dialerStaysInFront() {
        tap(R.string.lock_emergency_call)
        val opened = device.wait(Until.gone(By.pkg(app.packageName)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        assertTrue(inFront("the dialer opens"), opened)
        val dialer = device.currentPackageName
        runRecovery()

        val covered = lockComesBack()
        assertTrue(inFront("lock over $dialer=$covered"), !covered && device.currentPackageName == dialer)
    }

    private fun openSos() {
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) { tap(R.string.c02_send_sos_row) }
    }

    private fun startCountdown() {
        tap(R.string.sos_button)
        assertNotNull("the countdown runs", device.wait(Until.findObject(text(R.string.sos_stay_calm)), 4_000L))
    }

    private fun runRecovery() {
        ServiceRecovery.run(app)
    }

    private fun stopService() {
        EscapeTestSupport.runShell(instrumentation, "settings delete secure enabled_accessibility_services")
        assertTrue("our service stops", eventually { !AccessibilityMonitorService.isRunning })
    }

    private fun inFront(what: String) = "$what, ${EscapeTestSupport.focusSummary(instrumentation)}"

    private fun sosKeys(): List<String> = keysOf(server.alertBodies)

    /** The key of every SOS among [bodies]. One without a usable key fails the test; the body is not printed. */
    private fun keysOf(bodies: List<String>): List<String> = bodies.map(::JSONObject)
        .filter { it.optString("category") == "sos" }
        .map { sos ->
            val key = sos.opt("dedupeKey")
            assertTrue("every SOS carries a key", key is String && key.isNotBlank())
            key as String
        }

    private fun lockComesBack(): Boolean = device.wait(Until.hasObject(text(R.string.lock_locked_title)), 3_000L) == true

    private fun eventually(check: () -> Boolean): Boolean {
        val end = System.currentTimeMillis() + EscapeTestSupport.DEFAULT_TIMEOUT_MS
        while (System.currentTimeMillis() < end) {
            if (check()) return true
            device.waitForIdle(250)
        }
        return false
    }

    private fun tap(id: Int) {
        val found: UiObject2? = device.wait(Until.findObject(text(id)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        assertNotNull("${app.getString(id)} is there", found)
        found!!.click()
    }

    private fun text(id: Int): BySelector = By.pkg(app.packageName)
        .text(Pattern.compile(Pattern.quote(app.getString(id)), Pattern.CASE_INSENSITIVE))

    private companion object {
        const val DEVICE_ID = "test-device-recovery"
        const val CHILD_ID = "test-child-recovery"
        const val SOS_A = """{"category":"sos","dedupeKey":"a"}"""
    }
}
