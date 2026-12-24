package com.familyshield.agent.escape

import android.app.Application
import android.app.NotificationManager
import android.graphics.Point
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.CommandDispatcher
import com.familyshield.agent.commands.CommandPoller
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.setup.PairingActivity
import dagger.hilt.android.EntryPointAccessors
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Throwaway (verify/624-pause-notice, never merged): the real pause notice, opened, normal and large text. */
@RunWith(AndroidJUnit4::class)
class PauseNoticeShotsTest {
    private val ins = InstrumentationRegistry.getInstrumentation()
    private val app get() = ins.targetContext.applicationContext as Application
    private val device = UiDevice.getInstance(ins)
    private fun sh(c: String) = EscapeTestSupport.runShell(ins, c)

    @Test
    fun shots() {
        val poller = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java).commandPoller()
        val dispatcher = CommandPoller::class.java.getDeclaredField("dispatcher").apply { isAccessible = true }.get(poller)
        val post = CommandDispatcher::class.java.getDeclaredMethod("postPausedInternetNotification").apply { isAccessible = true }
        val nm = app.getSystemService(NotificationManager::class.java)
        sh("mkdir -p /sdcard/Download/shots"); sh("settings put global hide_error_dialogs 1")
        sh("pm grant ${app.packageName} android.permission.POST_NOTIFICATIONS")
        val cut = mutableListOf<String>()
        try {
            for (tag in listOf("en", "ar", "fr", "tr", "ur", "id", "ms")) for (scale in listOf("1.0", "2.0")) {
                sh("settings put system font_scale $scale")
                sh("cmd locale set-app-locales ${app.packageName} --user current --locales $tag")
                app.startActivity(
                    android.content.Intent(app, PairingActivity::class.java)
                        .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK or android.content.Intent.FLAG_ACTIVITY_CLEAR_TASK),
                )
                Thread.sleep(4_000)
                nm.cancelAll()
                post.invoke(dispatcher)
                sh("cmd statusbar expand-notifications"); Thread.sleep(2_500)
                val body = app.getString(R.string.notification_paused_internet_body)
                val title = app.getString(R.string.lock_paused_internet_title)
                // Open it, in case Android shows it closed.
                if (device.findObject(By.text(body)) == null) {
                    device.wait(Until.findObject(By.text(title)), 3_000)?.visibleCenter?.let { c: Point ->
                        device.swipe(c.x, c.y, c.x, c.y + 500, 40); Thread.sleep(1_500)
                    }
                }
                sh("screencap -p /sdcard/Download/shots/$tag-$scale.png")
                if (device.findObject(By.text(body)) == null) cut += "$tag $scale"
                sh("cmd statusbar collapse"); Thread.sleep(800)
            }
        } finally {
            sh("settings put system font_scale 1.0")
            sh("cmd locale set-app-locales ${app.packageName} --user current --locales \"\"")
            nm.cancelAll()
        }
        assertTrue("sentence not found: $cut", cut.isEmpty())
    }
}
