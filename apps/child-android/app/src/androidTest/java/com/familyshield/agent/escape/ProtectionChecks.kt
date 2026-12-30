package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.BlockActivity
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.sos.SosActivity
import java.util.regex.Pattern
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals

/** What must work whatever the notification setting is (osra-security#219): limits, lock, the emergency call and SOS. */
internal class ProtectionChecks(
    private val app: Application,
    private val device: UiDevice,
    private val server: LocalRulesServer,
    private val entry: WorkerEntryPoint,
) {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()

    fun allWork(state: String, rulesVersion: Int) {
        val target = EscapeTestSupport.findNonEssentialLaunchableApp(app)
        loadRules(rulesVersion, target.packageName)
        val block = EscapeTestSupport.awaitActivityResumed(app, BlockActivity::class.java) { app.startActivity(target.intent) }
        instrumentation.runOnMainSync {
            block.appBlocker.clearDebounce(target.packageName)
            block.finish()
        }
        loadRules(rulesVersion + 1, null)
        EscapeTestSupport.runShell(instrumentation, "am force-stop ${target.packageName}")
        device.pressHome()

        showLock()
        eventually("$state: the lock shows") { device.findObject(text(R.string.lock_locked_title)) }
        eventually("$state: the emergency call is there") { device.findObject(text(R.string.lock_emergency_call)) }

        eventually("$state: SOS is on the lock") { device.findObject(text(R.string.c02_send_sos_row)) }
        EscapeTestSupport.clearLockAndDismiss(app)
        eventually("$state: the lock is gone") { if (LockActivity.isShowing) null else true }
        device.pressHome()
        // Home that arrives late would cover the SOS page before it is up.
        eventually("$state: the home screen is in front") {
            if (EscapeTestSupport.focusSummary(instrumentation).substringBefore(" | ").contains(device.launcherPackageName)) true else null
        }

        sos(state) { app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }

        showLock()
        sos("$state, from the lock") {
            eventually("$state: SOS is on the lock") { device.findObject(text(R.string.c02_send_sos_row)) }.click()
        }
        EscapeTestSupport.clearLockAndDismiss(app)
        device.pressHome()
        device.waitForIdle()
    }

    private fun showLock() {
        LockState.set(app, LockActivity.MODE_LOCKED)
        EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED),
            )
        }
    }

    private fun sos(state: String, open: () -> Unit) {
        val before = sosCount()
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) { open() }
        eventually("$state: the SOS button is there") { device.findObject(text(R.string.sos_button)) }.click()
        eventually("$state: the SOS is posted") { if (sosCount() > before) true else null }
        app.startActivity(
            Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra(SosActivity.EXTRA_DISMISS, true),
        )
        device.pressHome()
        device.waitForIdle()
    }

    fun <T> eventually(what: String, timeoutMs: Long = EscapeTestSupport.DEFAULT_TIMEOUT_MS, read: () -> T?): T {
        val end = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < end) {
            read()?.let { return it }
            device.waitForIdle(250)
        }
        throw AssertionError(
            "$what (in front: ${EscapeTestSupport.focusSummary(instrumentation)}; sosShowing=${SosActivity.isShowing}, " +
                "lockShowing=${LockActivity.isShowing})",
        )
    }

    fun loadRules(version: Int, blocked: String?) {
        val rules = blocked?.let { """{"packageId":"$it","appName":"$it","action":"block","dailyLimitMinutes":0}""" }.orEmpty()
        server.rulesJsonBody = """{"id":"rules-219","rulesVersion":$version,"childId":"test-child-219",""" +
            """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},"appRules":[$rules]}"""
        assertEquals(version, runBlocking { entry.ruleRepository().refresh() }?.rulesVersion)
    }

    private fun sosCount() = server.alertBodies.count { it.contains("\"sos\"") }

    private fun text(id: Int) = By.pkg(app.packageName)
        .text(Pattern.compile(Pattern.quote(app.getString(id)), Pattern.CASE_INSENSITIVE))
}
