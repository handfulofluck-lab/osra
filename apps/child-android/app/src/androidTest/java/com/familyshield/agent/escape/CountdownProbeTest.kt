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
        val events = CopyOnWriteArrayList<Triple<Long, Int, Int>>()
        val automation = ins.getUiAutomation(android.app.UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
        button.click()
        Thread.sleep(500)
        val from = SystemClock.uptimeMillis()
        automation.setOnAccessibilityEventListener { events += Triple(it.eventTime, it.eventType, it.contentChangeTypes) }
        Thread.sleep(3_000)
        automation.setOnAccessibilityEventListener(null)
        app.startActivity(
            Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra(SosActivity.EXTRA_DISMISS, true),
        )
        val gaps = events.map { it.first }.filter { it >= from }.sorted().zipWithNext { a, b -> b - a }
        Log.i("PROBE", "events in 3 s: ${events.size}, longest rest ${gaps.maxOrNull()} ms")
        for ((kind, n) in events.groupingBy { AccessibilityEvent.eventTypeToString(it.second) + "/" + it.third }.eachCount()) {
            Log.i("PROBE", "$n x $kind")
        }
    }
}
