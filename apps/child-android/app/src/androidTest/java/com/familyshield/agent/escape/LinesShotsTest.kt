package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.content.Intent
import android.os.Bundle
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.UiDevice
import com.familyshield.agent.monitoring.WhatOsraChecksActivity
import com.familyshield.agent.setup.DisclosureActivity
import com.familyshield.agent.setup.DisclosureTopic
import com.familyshield.agent.setup.PairingActivity
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith

/** Throwaway (verify/2159-lines-shots, never merged): the pages whose texts osra#2159 changes. */
@RunWith(AndroidJUnit4::class)
class LinesShotsTest {
    private val ins = InstrumentationRegistry.getInstrumentation()
    private val app get() = ins.targetContext.applicationContext as Application
    private val device = UiDevice.getInstance(ins)
    private var top: Activity? = null
    private fun sh(c: String) = EscapeTestSupport.runShell(ins, c)

    private fun open(a: Class<*>) = repeat(2) {
        app.startActivity(
            Intent(app, a).putExtra(DisclosureActivity.EXTRA_TOPIC, DisclosureTopic.ACCESSIBILITY.name)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
        )
        Thread.sleep(3_000)
    }

    private fun pages(prefix: String, w: Int, h: Int) {
        var last = ""
        for (page in 1..25) {
            val file = "$DIR/$prefix-${page.toString().padStart(2, '0')}.png"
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
        app.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
            override fun onActivityResumed(a: Activity) { top = a }
            override fun onActivityCreated(a: Activity, b: Bundle?) = Unit
            override fun onActivityStarted(a: Activity) = Unit
            override fun onActivityPaused(a: Activity) = Unit
            override fun onActivityStopped(a: Activity) = Unit
            override fun onActivitySaveInstanceState(a: Activity, b: Bundle) = Unit
            override fun onActivityDestroyed(a: Activity) = Unit
        })
        sh("mkdir -p $DIR"); sh("input keyevent KEYCODE_WAKEUP"); sh("wm dismiss-keyguard")
        sh("settings put global hide_error_dialogs 1"); sh("settings put global sysui_demo_allowed 1")
        sh("am broadcast -a com.android.systemui.demo -e command enter")
        sh("am broadcast -a com.android.systemui.demo -e command clock -e hhmm 1200")
        val settings = dagger.hilt.android.EntryPointAccessors
            .fromApplication(app, com.familyshield.agent.di.WorkerEntryPoint::class.java).agentSettings()
        for (s in listOf(
            Shape("360", 720, 1560, "1.0", listOf("en", "ar")),
            Shape("320-200", 640, 1136, "2.0", listOf("en", "ar", "fr")),
        )) {
            sh("wm size ${s.w}x${s.h}"); sh("wm density 320"); sh("settings put system font_scale ${s.scale}")
            Thread.sleep(8_000)
            sh("am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS")
            for (tag in s.tags) {
                sh("cmd locale set-app-locales ${app.packageName} --user current --locales $tag")
                open(DisclosureActivity::class.java); pages("$tag-${s.name}-accessibility", s.w, s.h)
                open(PairingActivity::class.java); pages("$tag-${s.name}-welcome", s.w, s.h)
                // The last setup page needs a paired phone that has finished; draw it with the page's own code.
                open(PairingActivity::class.java)
                ins.runOnMainSync {
                    val a = top as PairingActivity
                    PairingActivity::class.java.declaredMethods.first { it.name == "renderC05Agreement" }
                        .apply { isAccessible = true }.invoke(a, emptyList<Any>(), null)
                }
                Thread.sleep(2_000); pages("$tag-${s.name}-lastpage", s.w, s.h)
                kotlinx.coroutines.runBlocking { settings.savePairing("http://127.0.0.1:9", "shots", "shots", "shots") }
                try {
                    open(WhatOsraChecksActivity::class.java); pages("$tag-${s.name}-notice", s.w, s.h)
                } finally {
                    kotlinx.coroutines.runBlocking { settings.clearPairing() }
                }
            }
        }
    }

    private data class Shape(val name: String, val w: Int, val h: Int, val scale: String, val tags: List<String>)

    private companion object { const val DIR = "/sdcard/Download/shots" }
}
