package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import com.familyshield.agent.setup.DisclosureActivity
import com.familyshield.agent.setup.DisclosureTopic
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith

/** Throwaway (verify/2020-preview-page, never merged): pictures of the message preview disclosure. */
@RunWith(AndroidJUnit4::class)
class PreviewShotsTest {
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
        // A still clock, so that two equal pictures mean the end of the page.
        sh("settings put global sysui_demo_allowed 1")
        sh("am broadcast -a com.android.systemui.demo -e command enter")
        sh("am broadcast -a com.android.systemui.demo -e command clock -e hhmm 1200")
        for ((name, density, scale) in listOf(Triple("normal", 320, "1.0"), Triple("320-large-text", 360, "2.0"))) {
            sh("wm size 720x1280"); sh("wm density $density"); sh("settings put system font_scale $scale")
            Thread.sleep(8_000)
            sh("am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS")
            for (tag in listOf("en", "ar")) {
                sh("cmd locale set-app-locales ${app.packageName} --user current --locales $tag")
                // The first start after a language change is recreated; the second one is photographed.
                repeat(2) {
                    app.startActivity(
                        Intent(app, DisclosureActivity::class.java)
                            .putExtra(DisclosureActivity.EXTRA_TOPIC, DisclosureTopic.MESSAGE_PREVIEWS.name)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
                    )
                    Thread.sleep(2_500)
                }
                var last = ""
                for (page in 1..15) {
                    val file = "$DIR/$tag-$name-${page.toString().padStart(2, '0')}.png"
                    sh("screencap -p $file")
                    val sum = sh("md5sum $file").substringBefore(' ')
                    if (sum == last) { sh("rm $file"); break }
                    last = sum
                    device.swipe(360, 1000, 360, 300, 60)
                    device.waitForIdle(); Thread.sleep(500)
                }
            }
        }
    }

    private companion object { const val DIR = "/sdcard/Download/shots" }
}
