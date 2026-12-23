package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.os.SystemClock
import androidx.compose.runtime.MutableState
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import androidx.test.uiautomator.UiDevice
import com.familyshield.agent.sos.SosActivity
import com.familyshield.agent.sos.SosDeliveryProgress
import com.familyshield.agent.sos.SosStateMachine
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith

/** Throwaway (verify/2056-sos-words, never merged): pictures of the screen after an SOS. No SOS is sent. */
@RunWith(AndroidJUnit4::class)
class SosWordsShotsTest {
    private val ins = InstrumentationRegistry.getInstrumentation()
    private val app get() = ins.targetContext.applicationContext as Application
    private val device = UiDevice.getInstance(ins)
    private fun sh(c: String) = EscapeTestSupport.runShell(ins, c)

    @After
    fun restore() {
        sh("settings delete global hide_error_dialogs"); sh("wm size reset"); sh("wm density reset"); sh("settings put system font_scale 1.0")
        sh("cmd locale set-app-locales ${app.packageName} --user current --locales \"\"")
    }

    @Test
    fun shots() {
        sh("mkdir -p $DIR"); sh("input keyevent KEYCODE_WAKEUP"); sh("wm dismiss-keyguard")
        sh("settings put global hide_error_dialogs 1")
        sh("settings put global sysui_demo_allowed 1")
        sh("am broadcast -a com.android.systemui.demo -e command enter")
        sh("am broadcast -a com.android.systemui.demo -e command clock -e hhmm 1200")
        sh("settings put system font_scale 1.0")
        Thread.sleep(5_000)
        for (tag in listOf("en", "ar")) shoot(tag, "sent-normal", offline = false, scroll = false)
        shoot("en", "offline-normal", offline = true, scroll = false)
        sh("wm size 720x1280"); sh("wm density 360"); sh("settings put system font_scale 2.0")
        Thread.sleep(8_000)
        sh("am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS")
        for (tag in listOf("en", "ar", "fr", "id", "ms", "tr", "ur")) shoot(tag, "sent-320-large", offline = false, scroll = true)
    }

    private fun shoot(tag: String, name: String, offline: Boolean, scroll: Boolean) {
        sh("cmd locale set-app-locales ${app.packageName} --user current --locales $tag")
        repeat(2) {
            app.startActivity(
                Intent(app, SosActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
            Thread.sleep(2_500)
        }
        ins.runOnMainSync {
            val activity = ActivityLifecycleMonitorRegistry.getInstance()
                .getActivitiesInStage(Stage.RESUMED).filterIsInstance<SosActivity>().first()
            fun <T> field(n: String): T {
                val f = SosActivity::class.java.getDeclaredField(n).apply { isAccessible = true }
                @Suppress("UNCHECKED_CAST")
                return f.get(activity) as T
            }
            val now = SystemClock.elapsedRealtime()
            val machine: SosStateMachine = field("machine")
            machine.start(now - 60_000)
            check(machine.tick(now) == SosStateMachine.State.Fired)
            val progress = SosDeliveryProgress().apply { if (offline) queued() else delivered() }
            SosActivity::class.java.getDeclaredField("progress").apply { isAccessible = true }.set(activity, progress)
            val cycle: MutableState<Int> = field("cycle\$delegate")
            cycle.value += 1
        }
        Thread.sleep(1_000)
        var last = ""
        for (page in 1..(if (scroll) 8 else 1)) {
            val file = "$DIR/$tag-$name-$page.png"
            sh("screencap -p $file")
            val sum = sh("md5sum $file").substringBefore(' ')
            if (sum == last) { sh("rm $file"); break }
            last = sum
            if (scroll) { device.swipe(360, 1000, 360, 300, 60); device.waitForIdle(); Thread.sleep(700) }
        }
    }

    private companion object { const val DIR = "/sdcard/Download/shots" }
}
