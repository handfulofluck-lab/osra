package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Bitmap
import android.os.Bundle
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.Direction
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.R
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.setup.OnboardingPolicy
import com.familyshield.agent.setup.OnboardingPolicy.Grant
import com.familyshield.agent.setup.PairingActivity
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.Locale

/**
 * Opens the pages of the first setup on a real Android, in English and Arabic, with normal and with the largest text,
 * and keeps the pictures with the run (artifact `child-android-setup-pictures`). People read the pictures; the test
 * itself only checks that each page is on the screen. The pages are the app's own: the private function that draws a
 * page is called with every permission missing, so nothing has to be switched on or off on the phone.
 *
 * Mutant: draw another page's title, or leave a page out of `PairingActivity` -> the test names the page.
 */
@RunWith(AndroidJUnit4::class)
class SetupPicturesInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app = instrumentation.targetContext.applicationContext as Application
    private val ownPkg = app.packageName
    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private var screen: Activity? = null

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.clearLockAndDismiss(app)
        // The Accessibility page goes on by itself when the service runs.
        EscapeTestSupport.turnAccessibilityMonitorOff(instrumentation)
        runBlocking { EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java).agentSettings().clearPairing() }
        EscapeTestSupport.clearParentCodeAndGrace(app)
        server = LocalRulesServer().apply { parentHasNotAnswered = true }
    }

    @After
    fun tearDown() {
        screen?.let { open -> instrumentation.runOnMainSync { open.finish() } }
        server.close()
        device.pressHome()
        setPhone(locale = "", fontScale = "1.0")
        device.waitForIdle()
    }

    @Test
    fun english() = pictures("en", largest = false)

    @Test
    fun englishLargestText() = pictures("en", largest = true)

    @Test
    fun arabic() = pictures("ar", largest = false)

    @Test
    fun arabicLargestText() = pictures("ar", largest = true)

    private fun pictures(language: String, largest: Boolean) {
        device.pressHome()
        setPhone(language, if (largest) "2.0" else "1.0")
        val words = app.createConfigurationContext(
            Configuration(app.resources.configuration).apply { setLocale(Locale.forLanguageTag(language)) },
        )
        val name = { page: String -> "$page-$language-${if (largest) "largest" else "normal"}" }
        var activity = open()
        val rows = OnboardingPolicy.rows(BuildConfig.CAPTURE_NOTIFICATIONS) { false }
            .map { if (it.grant == Grant.NOTIFICATIONS) it.copy(required = true) else it }

        for (row in rows) {
            draw(activity, "showPermissionStep", List::class.java to rows, OnboardingPolicy.Row::class.java to row, Boolean::class.java to true)
            keep(name(row.grant.name.lowercase()), words.getString(row.grant.c05TitleRes))
        }
        draw(activity, "showStaleKnoxAdmin")
        keep(name("samsung_old_admin"), words.getString(R.string.admin_stale_title))
        draw(activity, "renderC05Agreement", List::class.java to rows, RuleSetDto::class.java to null)
        keep(name("last_page"), words.getString(R.string.c05_agreement_title))

        activity = waitForParent(activity, words)
        keep(name("waiting_for_parent"), words.getString(R.string.pair_waiting))
        screen = activity
    }

    /** The code comes back the way it does after a rotation, and the server answers "the parent hasn't tapped yet". */
    private fun waitForParent(first: Activity, words: Context): PairingActivity {
        val typed = object : SimpleActivityLifecycleCallbacks() {
            override fun onActivityPostSaveInstanceState(activity: Activity, outState: Bundle) {
                if (activity !== first) return
                outState.putString("typed_pair_server", server.baseUrl)
                outState.putString("typed_pair_code", "442442")
                // The pages drawn before left their own step here. With it the phone would sometimes go back to that step.
                outState.remove("guided_stage")
            }
        }
        app.registerActivityLifecycleCallbacks(typed)
        val form = try {
            EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java) { instrumentation.runOnMainSync { first.recreate() } }
        } finally {
            app.unregisterActivityLifecycleCallbacks(typed)
        }
        screen = form
        find("the code form", words.getString(R.string.c05_pair_connect)).click()
        return form
    }

    private fun open(): PairingActivity = EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 12_000L) {
        app.startActivity(
            Intent(app, PairingActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
        )
    }.also {
        screen = it
        device.waitForIdle()
    }

    private fun draw(activity: Activity, page: String, vararg arguments: Pair<Class<*>, Any?>) {
        val function = PairingActivity::class.java.getDeclaredMethod(page, *arguments.map { it.first }.toTypedArray())
        function.isAccessible = true
        instrumentation.runOnMainSync { function.invoke(activity, *arguments.map { it.second }.toTypedArray()) }
    }

    /** One picture, and one more for each screenful below it. */
    private fun keep(name: String, title: String) {
        find(name, title)
        device.waitForIdle()
        var shot = takePicture()
        save(name, shot)
        for (part in 2..MAX_PARTS) {
            val list = device.findObject(By.pkg(ownPkg).scrollable(true)) ?: return
            list.scroll(Direction.DOWN, 0.8f)
            device.waitForIdle()
            val next = takePicture()
            if (next.sameAs(shot)) return
            save("$name-$part", next)
            shot = next
        }
    }

    private fun find(page: String, text: String) = device.wait(Until.findObject(By.pkg(ownPkg).text(text)), EscapeTestSupport.DEFAULT_TIMEOUT_MS)
        .also { assertNotNull("$page is on the screen (focus: ${EscapeTestSupport.focusSummary(instrumentation)}, words: ${words()})", it) }!!

    private fun words() = device.findObjects(By.pkg(ownPkg)).mapNotNull { runCatching { it.text }.getOrNull() }.take(12)

    private fun takePicture(): Bitmap =
        checkNotNull(instrumentation.uiAutomation.takeScreenshot()) { "Android gave no picture" }.copy(Bitmap.Config.ARGB_8888, false)

    private fun save(name: String, picture: Bitmap) {
        val folder = InstrumentationRegistry.getArguments().getString("additionalTestOutputDir")
        assertNotNull("Gradle gives a folder it copies from the phone", folder)
        val file = File(folder!!, "setup-$name.png").apply { parentFile?.mkdirs() }
        assertTrue(file.outputStream().use { picture.compress(Bitmap.CompressFormat.PNG, 100, it) })
    }

    private fun setPhone(locale: String, fontScale: String) {
        EscapeTestSupport.runShell(instrumentation, "settings put system font_scale $fontScale")
        EscapeTestSupport.runShell(
            instrumentation,
            "cmd locale set-app-locales $ownPkg --user current --locales ${locale.ifEmpty { "\"\"" }}",
        )
        device.waitForIdle()
    }

    private companion object {
        const val MAX_PARTS = 5
    }
}
