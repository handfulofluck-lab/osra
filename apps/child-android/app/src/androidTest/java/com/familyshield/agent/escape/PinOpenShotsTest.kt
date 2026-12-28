package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.content.Intent
import android.widget.Button
import android.widget.EditText
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.security.LockPinActivity
import org.junit.Test
import org.junit.runner.RunWith

/** Throwaway (verify/2266-shots, never merged). */
@RunWith(AndroidJUnit4::class)
class PinOpenShotsTest {
    private val ins = InstrumentationRegistry.getInstrumentation()
    private val app get() = ins.targetContext.applicationContext as Application
    private val device = UiDevice.getInstance(ins)
    private fun sh(c: String) = EscapeTestSupport.runShell(ins, c)
    private fun shot(n: String) {
        repeat(3) { (device.findObject(By.res("android:id/aerr_close")) ?: return@repeat).click(); Thread.sleep(1_000) }
        device.waitForIdle(); Thread.sleep(800); sh("screencap -p /sdcard/Download/shots/$n.png")
    }
    private fun scrollEnd() = repeat(4) { device.swipe(device.displayWidth / 2, device.displayHeight * 3 / 4, device.displayWidth / 2, device.displayHeight / 5, 20) }

    @Test
    fun shots() {
        EscapeTestSupport.seedParentCode(app)
        try {
            for ((tag, night, scale) in listOf(
                Triple("en", false, "1.0"), Triple("en", true, "1.0"), Triple("ar", false, "1.0"), Triple("ar", true, "1.0"),
                Triple("en", false, "2.0"), Triple("ar", false, "2.0"), Triple("fr", false, "2.0"), Triple("ms", false, "2.0"),
                Triple("tr", false, "2.0"), Triple("ur", false, "2.0"), Triple("id", false, "2.0"),
            )) {
                val n = "$tag-${if (night) "dark" else "light"}-$scale"
                sh("cmd uimode night ${if (night) "yes" else "no"}")
                sh("settings put system font_scale $scale")
                sh("cmd locale set-app-locales ${app.packageName} --user current --locales $tag")
                Thread.sleep(1_500)
                LockState.set(app, LockActivity.MODE_LOCKED)
                val lock = EscapeTestSupport.awaitActivityResumed(app, LockActivity::class.java) {
                    app.startActivity(Intent(app, LockActivity::class.java).putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_LOCKED)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
                }
                Thread.sleep(1_500)
                shot("$n-1-lock"); if (scale == "2.0") { scrollEnd(); shot("$n-1-lock-end") }
                val gate: Activity = EscapeTestSupport.awaitActivityResumed(app, LockPinActivity::class.java) {
                    ins.runOnMainSync { lock.startActivity(Intent(lock, LockPinActivity::class.java)) }
                }
                Thread.sleep(1_500)
                shot("$n-2-pin")
                ins.runOnMainSync {
                    val root = gate.window.decorView
                    EscapeTestSupport.findViews(root, EditText::class.java).single().setText(EscapeTestSupport.validTestCode())
                    EscapeTestSupport.findViews(root, Button::class.java).first { it.text.toString() == gate.getString(R.string.pin_gate_continue) }.performClick()
                }
                Thread.sleep(1_500)
                shot("$n-3-time"); if (scale == "2.0") { scrollEnd(); shot("$n-3-time-end") }
                ins.runOnMainSync { gate.finish() }
            }
        } catch (t: Throwable) { shot("failed"); throw t } finally {
            LockState.clear(app)
            sh("settings put system font_scale 1.0"); sh("cmd uimode night no")
            sh("cmd locale set-app-locales ${app.packageName} --user current --locales en")
        }
    }
}
