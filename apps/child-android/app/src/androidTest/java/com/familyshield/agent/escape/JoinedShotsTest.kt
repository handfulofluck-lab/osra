package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import com.familyshield.agent.monitoring.NotificationsOffActivity
import com.familyshield.agent.monitoring.WhatOsraChecksActivity
import org.junit.After
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Throwaway (verify/2021-joined-shots, never merged): the two pages of osra#2021 at 200 % text. */
@RunWith(AndroidJUnit4::class)
class JoinedShotsTest {
    private val ins = InstrumentationRegistry.getInstrumentation()
    private val app get() = ins.targetContext.applicationContext as Application
    private val device = UiDevice.getInstance(ins)
    private val missing = mutableListOf<String>()
    private fun sh(c: String) = EscapeTestSupport.runShell(ins, c)

    // Twice, because the first start after a change of size or language can still show the old one.
    private fun open(a: Class<*>, name: String) {
        repeat(2) {
            app.startActivity(Intent(app, a).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
            Thread.sleep(3_000)
        }
        if (!sh("dumpsys activity activities").lines().any { "ResumedActivity" in it && a.simpleName in it }) missing += name
    }

    private fun pages(prefix: String, w: Int, h: Int) {
        var last = ""
        for (page in 1..12) {
            val file = "$DIR/$prefix-$page.png"
            sh("screencap -p $file")
            val sum = sh("md5sum $file").substringBefore(' ')
            if (sum == last) { sh("rm $file"); return }
            last = sum
            device.swipe(w / 2, h * 11 / 20, w / 2, h / 4, 60)
            device.waitForIdle(); Thread.sleep(600)
        }
    }

    @After
    fun restore() {
        sh("settings delete global hide_error_dialogs"); sh("wm size reset"); sh("wm density reset"); sh("settings put system font_scale 1.0")
        sh("cmd locale set-app-locales ${app.packageName} --user current --locales \"\"")
    }

    @Test
    fun shots() {
        sh("mkdir -p $DIR"); sh("input keyevent KEYCODE_WAKEUP"); sh("wm dismiss-keyguard")
        sh("settings put global hide_error_dialogs 1"); sh("settings put global sysui_demo_allowed 1")
        sh("am broadcast -a com.android.systemui.demo -e command enter")
        sh("am broadcast -a com.android.systemui.demo -e command clock -e hhmm 1200")
        val settings = dagger.hilt.android.EntryPointAccessors
            .fromApplication(app, com.familyshield.agent.di.WorkerEntryPoint::class.java).agentSettings()
        for ((name, w, h) in listOf(Triple("360", 720, 1560), Triple("320", 640, 1136))) {
            sh("wm size ${w}x$h"); sh("wm density 320"); sh("settings put system font_scale 2.0")
            Thread.sleep(8_000)
            sh("am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS")
            for (tag in listOf("en", "ar")) {
                sh("cmd locale set-app-locales ${app.packageName} --user current --locales $tag")
                assertTrue("paired", kotlinx.coroutines.runBlocking { settings.savePairing("http://127.0.0.1:9", "shots", "shots", "shots", "shots") })
                try {
                    open(NotificationsOffActivity::class.java, "$tag-$name-off"); pages("$tag-$name-off", w, h)
                    open(WhatOsraChecksActivity::class.java, "$tag-$name-checks"); pages("$tag-$name-checks", w, h)
                } finally {
                    kotlinx.coroutines.runBlocking { settings.clearPairing() }
                }
            }
        }
        assertTrue("not on the screen: $missing", missing.isEmpty())
    }

    private companion object { const val DIR = "/sdcard/Download/shots" }
}
