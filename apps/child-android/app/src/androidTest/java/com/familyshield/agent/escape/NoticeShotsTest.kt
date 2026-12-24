package com.familyshield.agent.escape

import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.familyshield.agent.monitoring.MonitoringNotice
import com.familyshield.agent.monitoring.NotificationsOffActivity
import com.familyshield.agent.monitoring.WhatOsraChecksActivity
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Throwaway (verify/2021-notice-shots, never merged): the notice in the shade, and the screen after it was turned off. */
@RunWith(AndroidJUnit4::class)
class NoticeShotsTest {
    private val ins = InstrumentationRegistry.getInstrumentation()
    private val app get() = ins.targetContext.applicationContext as Application
    private fun sh(c: String) = EscapeTestSupport.runShell(ins, c)
    private fun locale(tag: String) = sh("cmd locale set-app-locales ${app.packageName} --user current --locales $tag")
    private fun open(a: Class<*>) {
        app.startActivity(Intent(app, a).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        Thread.sleep(3_000)
    }

    @After
    fun restore() {
        sh("cmd statusbar collapse"); sh("cmd uimode night no"); sh("wm size reset"); sh("wm density reset")
        sh("settings delete global hide_error_dialogs"); locale("\"\"")
    }

    @Test
    fun shots() {
        sh("mkdir -p $DIR"); sh("input keyevent KEYCODE_WAKEUP"); sh("wm dismiss-keyguard")
        sh("settings put global hide_error_dialogs 1")
        sh("pm grant ${app.packageName} android.permission.POST_NOTIFICATIONS")
        sh("wm size 720x1560"); sh("wm density 320")
        Thread.sleep(8_000)
        for (tag in listOf("en", "ar")) {
            locale(tag)
            repeat(2) { open(WhatOsraChecksActivity::class.java) } // an open page brings the new language into the app
            MonitoringNotice.show(app)
            assertTrue(MonitoringNotice.canShow(app))
            for (night in listOf("no", "yes")) {
                sh("cmd uimode night $night"); Thread.sleep(2_500)
                sh("cmd statusbar expand-notifications"); Thread.sleep(2_500)
                sh("screencap -p $DIR/$tag-notice-${if (night == "no") "light" else "dark"}.png")
                sh("cmd statusbar collapse"); Thread.sleep(1_000)
            }
        }
        // Off, as after the switch in Android's settings: an app may lower its own channel, never raise it again.
        app.getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(MonitoringNotice.CHANNEL, "off", NotificationManager.IMPORTANCE_NONE),
        )
        assertFalse(MonitoringNotice.canShow(app))
        for (tag in listOf("en", "ar")) {
            locale(tag)
            for (night in listOf("no", "yes")) {
                sh("cmd uimode night $night"); Thread.sleep(2_000)
                repeat(2) { open(NotificationsOffActivity::class.java) }
                sh("screencap -p $DIR/$tag-off-${if (night == "no") "light" else "dark"}.png")
            }
        }
        // What a tap on the notice opens. It needs a paired phone; the address answers nothing.
        val settings = dagger.hilt.android.EntryPointAccessors
            .fromApplication(app, com.familyshield.agent.di.WorkerEntryPoint::class.java).agentSettings()
        kotlinx.coroutines.runBlocking { settings.savePairing("http://127.0.0.1:9", "shots", "shots", "shots") }
        try {
            for (tag in listOf("en", "ar")) {
                locale(tag)
                for (night in listOf("no", "yes")) {
                    sh("cmd uimode night $night"); Thread.sleep(2_000)
                    repeat(2) { open(WhatOsraChecksActivity::class.java) }
                    sh("screencap -p $DIR/$tag-tap-${if (night == "no") "light" else "dark"}.png")
                }
            }
        } finally {
            kotlinx.coroutines.runBlocking { settings.clearPairing() }
        }
    }

    private companion object { const val DIR = "/sdcard/Download/shots" }
}
