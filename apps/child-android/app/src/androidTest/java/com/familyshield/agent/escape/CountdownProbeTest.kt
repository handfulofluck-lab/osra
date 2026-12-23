package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.os.SystemClock
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.sos.SosActivity
import java.util.concurrent.CopyOnWriteArrayList
import org.junit.Test
import org.junit.runner.RunWith

/** Throwaway (never merged): how many accessibility events the countdown sends. Cancelled before it fires. */
@RunWith(AndroidJUnit4::class)
class CountdownProbeTest {
    @Test
    fun events() {
        val ins = InstrumentationRegistry.getInstrumentation()
        val app = ins.targetContext.applicationContext as Application
        val device = EscapeTestSupport.configureUiDevice(ins)
        EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
            app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
        val button = device.wait(Until.findObject(By.pkg(app.packageName).text(app.getString(R.string.sos_button))), 10_000L)
        val automation = ins.getUiAutomation(android.app.UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
        val kinds = CopyOnWriteArrayList<String>()
        automation.setOnAccessibilityEventListener { kinds += AccessibilityEvent.eventTypeToString(it.eventType) + "/" + it.contentChangeTypes }
        button.click()
        val t0 = SystemClock.uptimeMillis()
        repeat(3) {
            Thread.sleep(400)
            Log.i("PROBE", "after ${SystemClock.uptimeMillis() - t0} ms on screen: ${texts(automation.rootInActiveWindow)}")
        }
        val w = SystemClock.uptimeMillis()
        val idle = runCatching { automation.waitForIdle(500, 2_500) }.isSuccess
        Log.i("PROBE", "at rest for 500 ms: $idle after ${SystemClock.uptimeMillis() - w} ms; events ${kinds.size}: ${kinds.groupingBy { it }.eachCount()}")
        automation.setOnAccessibilityEventListener(null)
        app.startActivity(
            Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra(SosActivity.EXTRA_DISMISS, true),
        )
    }

    private fun texts(n: android.view.accessibility.AccessibilityNodeInfo?): List<String> =
        if (n == null) emptyList() else listOfNotNull(n.text?.toString()) + (0 until n.childCount).flatMap { texts(n.getChild(it)) }
}
