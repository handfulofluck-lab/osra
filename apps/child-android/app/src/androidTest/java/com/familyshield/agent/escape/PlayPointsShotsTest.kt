package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.setup.ApproximateLocation
import com.familyshield.agent.setup.DisclosureActivity
import com.familyshield.agent.setup.DisclosureTopic
import com.familyshield.agent.setup.NotificationQuestion
import com.familyshield.agent.setup.OnboardingPolicy
import com.familyshield.agent.setup.OnboardingPolicy.Grant
import com.familyshield.agent.setup.PairingActivity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Throwaway (verify/2414-shots, never merged): the location and notification steps, pictures and taps. */
@RunWith(AndroidJUnit4::class)
class PlayPointsShotsTest {
    private val ins = InstrumentationRegistry.getInstrumentation()
    private val app get() = ins.targetContext.applicationContext as Application
    private val device = UiDevice.getInstance(ins)
    private lateinit var activity: Activity
    private fun sh(c: String) = EscapeTestSupport.runShell(ins, c)
    private fun closeAnr() {
        repeat(3) {
            val b = device.findObject(By.res("android:id/aerr_close")) ?: device.findObject(By.text("Close app")) ?: return
            runCatching { b.click() }; Thread.sleep(1_500)
        }
    }
    private fun shot(n: String) { closeAnr(); device.waitForIdle(); Thread.sleep(700); sh("screencap -p /sdcard/Download/shots/$n.png") }

    private fun open(tag: String, night: Boolean, scale: String) {
        sh("cmd uimode night ${if (night) "yes" else "no"}")
        sh("settings put system font_scale $scale")
        sh("cmd locale set-app-locales ${app.packageName} --user current --locales $tag")
        Thread.sleep(1_500)
        activity = EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java) {
            app.startActivity(Intent(app, PairingActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        }
        Thread.sleep(2_500)
    }

    @Suppress("UNCHECKED_CAST")
    private fun rows(): List<OnboardingPolicy.Row> = PairingActivity::class.java.getDeclaredMethod("currentOnboardingRows")
        .apply { isAccessible = true }.invoke(activity) as List<OnboardingPolicy.Row>

    private fun step(g: Grant) {
        ins.runOnMainSync {
            val all = rows()
            PairingActivity::class.java.getDeclaredMethod("showPermissionStep", List::class.java, OnboardingPolicy.Row::class.java, Boolean::class.javaPrimitiveType)
                .apply { isAccessible = true }.invoke(activity, all, all.single { it.grant == g }, true)
        }
        device.waitForIdle()
    }

    private fun scrollEnd() { repeat(4) { device.swipe(device.displayWidth / 2, device.displayHeight * 3 / 4, device.displayWidth / 2, device.displayHeight / 5, 20) } }
    private fun tap(res: Int) {
        closeAnr()
        val text = activity.getString(res)
        val o = device.wait(Until.findObject(By.text(text)), 3_000) ?: run { scrollEnd(); device.wait(Until.findObject(By.text(text)), 3_000) }
        checkNotNull(o) { "no button: $text" }.click()
    }
    private fun missing(g: Grant): Boolean { var m = false; ins.runOnMainSync { m = g in OnboardingPolicy.missingRequired(rows()) }; return m }

    @Test
    fun shots() {
        sh("settings put global hide_error_dialogs 1")
        try {
            for ((tag, night, scale) in listOf(
                Triple("en", false, "1.0"), Triple("en", true, "1.0"), Triple("ar", false, "1.0"), Triple("ar", true, "1.0"),
                Triple("ar", false, "2.0"), Triple("en", false, "2.0"), Triple("fr", false, "2.0"), Triple("ms", false, "2.0"),
                Triple("tr", false, "2.0"), Triple("ur", false, "2.0"), Triple("id", false, "2.0"),
            )) {
                val n = "$tag-${if (night) "dark" else "light"}-$scale"
                open(tag, night, scale)
                for (g in listOf(Grant.LOCATION, Grant.NOTIFICATIONS)) {
                    step(g); shot("$n-${g.name.lowercase()}")
                    if (scale == "2.0") { scrollEnd(); shot("$n-${g.name.lowercase()}-end") }
                }
                if (scale == "1.0" && !night) {
                    app.startActivity(Intent(app, DisclosureActivity::class.java).putExtra(DisclosureActivity.EXTRA_TOPIC, DisclosureTopic.ACCESSIBILITY.name).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    Thread.sleep(2_000)
                    device.swipe(device.displayWidth / 2, device.displayHeight / 2, device.displayWidth / 2, device.displayHeight / 5, 20)
                    shot("$n-disclosure"); device.pressBack()
                }
            }
            // The taps, in English.
            open("en", false, "1.0")
            assertTrue("approximate only is open", missing(Grant.LOCATION))
            assertTrue("the question is open", missing(Grant.NOTIFICATIONS))
            step(Grant.LOCATION)
            tap(R.string.location_action_precise)
            tap(R.string.disclosure_agree)
            assertTrue("Android's own question", device.wait(Until.hasObject(By.pkg(java.util.regex.Pattern.compile(".*permissioncontroller"))), 8_000))
            shot("android-location")
            Thread.sleep(1_500); device.pressBack(); Thread.sleep(2_500)
            shot("after-back")
            assertTrue("going back stays in the app", device.hasObject(By.pkg(app.packageName)))
            step(Grant.LOCATION)
            tap(R.string.location_approximate_keep); Thread.sleep(2_000)
            assertTrue(ApproximateLocation.isKept(app)); assertFalse("kept", missing(Grant.LOCATION))
            step(Grant.NOTIFICATIONS)
            tap(R.string.pin_gate_continue)
            assertTrue("Android's own question", device.wait(Until.hasObject(By.pkg(java.util.regex.Pattern.compile(".*permissioncontroller"))), 8_000))
            shot("android-notifications")
            checkNotNull(device.findObject(By.res(java.util.regex.Pattern.compile(".*permission_deny_button")))).click(); Thread.sleep(2_000)
            assertFalse("a no is an answer", missing(Grant.NOTIFICATIONS))
            assertEquals("the next step is another one", null, device.findObject(By.text(activity.getString(R.string.c05_grant_notifications_why))))
            shot("after-no")
            NotificationQuestion.clear(app)
            step(Grant.NOTIFICATIONS)
            tap(R.string.disclosure_not_now); Thread.sleep(2_000)
            assertFalse("Not now is an answer", missing(Grant.NOTIFICATIONS))
            // Android refuses by itself: the app's page opens.
            ApproximateLocation.clear(app)
            sh("pm set-permission-flags ${app.packageName} android.permission.ACCESS_FINE_LOCATION user-fixed")
            step(Grant.LOCATION)
            tap(R.string.location_action_precise); tap(R.string.disclosure_agree); Thread.sleep(3_000)
            shot("app-page")
            assertTrue("the app's page", device.hasObject(By.pkg("com.android.settings")))
        } catch (t: Throwable) { shot("failed"); throw t } finally {
            sh("settings put system font_scale 1.0"); sh("cmd uimode night no")
        }
    }
}
