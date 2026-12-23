package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import android.os.SystemClock
import androidx.compose.runtime.MutableState
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.sos.SosDeliveryProgress.Status
import com.familyshield.agent.sos.SosNotSentActivity
import com.familyshield.agent.sos.SosNotSentNotice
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

    private enum class Case { SENDING, OFFLINE, NO_ANSWER, EXPIRED, FAILED }

    @Test
    fun shots() {
        sh("mkdir -p $DIR"); sh("input keyevent KEYCODE_WAKEUP"); sh("wm dismiss-keyguard")
        sh("settings put global hide_error_dialogs 1")
        sh("settings put system font_scale 1.0")
        Thread.sleep(5_000)
        for (tag in listOf("en", "ar")) for (c in Case.entries) shoot(tag, c, "normal", false)
        notice()
        sh("wm size 720x1280"); sh("wm density 360"); sh("settings put system font_scale 2.0")
        Thread.sleep(8_000)
        for (tag in listOf("en", "ar", "fr", "id", "ms", "tr", "ur")) shoot(tag, Case.OFFLINE, "320-large", true)
        for (tag in listOf("en", "ar", "tr")) {
            locale(tag)
            repeat(2) { app.startActivity(open(SosNotSentActivity.intent(app, Status.FAILED))); Thread.sleep(2_500) }
            pages("$tag-closed-320-large")
        }
    }

    private fun locale(tag: String) = sh("cmd locale set-app-locales ${app.packageName} --user current --locales $tag")
    private fun open(i: Intent) = i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
    private fun cap(name: String) { sh("screencap -p $DIR/$name.png") }

    /** The hard case: a phone with a PIN whose owner shows all notification content on the locked screen. */
    private fun notice() {
        locale("en")
        sh("locksettings set-pin 1234")
        sh("settings put secure lock_screen_show_notifications 1")
        sh("settings put secure lock_screen_allow_private_notifications 1")
        sh("input keyevent KEYCODE_HOME")
        SosNotSentNotice.show(app, Status.EXPIRED)
        Thread.sleep(1_500); cap("en-notice-1-unlocked")
        Thread.sleep(6_000); sh("cmd statusbar expand-notifications"); Thread.sleep(2_000); cap("en-notice-2-shade")
        sh("cmd statusbar collapse"); sh("input keyevent KEYCODE_SLEEP"); Thread.sleep(2_000)
        sh("input keyevent KEYCODE_WAKEUP"); Thread.sleep(2_500); cap("en-notice-3-locked")
        val n = device.findObject(By.text("Please open the app"))
        android.util.Log.i("PROBE", "on lock screen: ${n != null}")
        n?.click(); Thread.sleep(2_500); cap("en-notice-4-tapped-while-locked")
        sh("input text 1234"); sh("input keyevent KEYCODE_ENTER"); Thread.sleep(3_500); cap("en-notice-5-unlocked-after-tap")
        SosNotSentNotice.show(app, Status.EXPIRED); Thread.sleep(500)
        app.startActivity(open(Intent(app, PairingActivity::class.java))); Thread.sleep(4_000); cap("en-notice-6-opened-by-icon")
        sh("locksettings clear --old 1234")
    }

    private fun shoot(tag: String, case: Case, name: String, scroll: Boolean) {
        locale(tag)
        val offline = case == Case.OFFLINE
        if (offline) { sh("svc wifi disable"); sh("svc data disable"); Thread.sleep(4_000) }
        repeat(2) { app.startActivity(open(Intent(app, SosActivity::class.java))); Thread.sleep(2_500) }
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
            val progress = SosDeliveryProgress().apply {
                queued()
                if (case == Case.EXPIRED) failed(Status.EXPIRED) else if (case == Case.FAILED) failed()
            }
            SosActivity::class.java.getDeclaredField("progress").apply { isAccessible = true }.set(activity, progress)
            val cycle: MutableState<Int> = field("cycle\$delegate")
            cycle.value += 1
        }
        Thread.sleep(if (case == Case.NO_ANSWER) 12_000 else 1_500)
        pages("$tag-${case.name.lowercase()}-$name", scroll)
        if (offline) { sh("svc wifi enable"); sh("svc data enable"); Thread.sleep(5_000) }
    }

    private fun pages(name: String, scroll: Boolean = true) {
        var last = ""
        for (page in 1..(if (scroll) 8 else 1)) {
            val file = "$DIR/$name-$page.png"
            sh("screencap -p $file")
            val sum = sh("md5sum $file").substringBefore(' ')
            if (sum == last) { sh("rm $file"); break }
            last = sum
            if (scroll) { device.swipe(360, 1000, 360, 300, 60); device.waitForIdle(); Thread.sleep(700) }
        }
    }

    private companion object { const val DIR = "/sdcard/Download/shots" }
}
