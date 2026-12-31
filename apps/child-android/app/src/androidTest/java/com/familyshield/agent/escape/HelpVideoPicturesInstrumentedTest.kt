package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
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
import com.familyshield.agent.setup.DisclosureActivity
import com.familyshield.agent.setup.DisclosureTopic
import com.familyshield.agent.setup.LocationStatus
import com.familyshield.agent.setup.OnboardingPolicy
import com.familyshield.agent.setup.OnboardingPolicy.Grant
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.setup.SetupCompletionStore
import com.familyshield.agent.sos.SosActivity
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.Locale

/** Pictures for the help videos (osra#2658). Never merged: a branch for one run. A missing page is reported, not hidden. */
@RunWith(AndroidJUnit4::class)
class HelpVideoPicturesInstrumentedTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app = instrumentation.targetContext.applicationContext as Application
    private val own = app.packageName
    private val entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private var language = "en"
    private val missing = mutableListOf<String>()

    @Before fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        EscapeTestSupport.clearLockAndDismiss(app)
        EscapeTestSupport.turnAccessibilityMonitorOff(instrumentation)
        runBlocking { entry.agentSettings().clearPairing() }
        EscapeTestSupport.clearParentCodeAndGrace(app)
        server = LocalRulesServer().apply { parentHasNotAnswered = true }
        shell("settings put global sysui_demo_allowed 1")
        shell("am broadcast -a com.android.systemui.demo -e command enter")
        shell("am broadcast -a com.android.systemui.demo -e command clock -e hhmm 1024")
        shell("am broadcast -a com.android.systemui.demo -e command notifications -e visible false")
        shell("am broadcast -a com.android.systemui.demo -e command battery -e level 100 -e plugged false")
        shell("am broadcast -a com.android.systemui.demo -e command network -e wifi show -e level 4 -e fully true")
    }

    @After fun tearDown() {
        server.close()
        runBlocking { entry.agentSettings().clearPairing() }
        EscapeTestSupport.clearParentCodeAndGrace(app)
        device.pressHome()
        shell("am broadcast -a com.android.systemui.demo -e command exit")
        shell("cmd locale set-app-locales $own --user current --locales \"\"")
    }



    private fun dump(name: String) = File(folder(), "setup-$language-$name.xml").outputStream().use { device.dumpWindowHierarchy(it) }

    private fun shot(name: String) { device.waitForIdle(); Thread.sleep(1_500); keep(name); runCatching { dump(name) } }

    private fun tap(text: String, scroll: Boolean = false) {
        repeat(if (scroll) 14 else 1) {
            val seen = device.wait(Until.findObject(By.textContains(text)), if (scroll) 700L else 5_000L)
            if (seen != null) { seen.click(); return }
            if (scroll) device.findObject(By.scrollable(true))?.scroll(Direction.DOWN, 0.7f)
        }
        error("no '$text' on the page")
    }

    private fun ask(grant: Grant, agree: Boolean) {
        val activity = open()
        draw(activity, "requestGrant", Grant::class.java to grant)
        if (agree) tap(word(R.string.disclosure_agree))
    }

    /** Android's own pages, opened by the app's own buttons. */
    @Test fun systemPages() {
        language = "en"
        page("s-location") { ask(Grant.LOCATION, true); shot("s-location-1"); tap("While using the app"); shot("s-location-2")
            if (device.findObject(By.textContains("Allow all the time")) == null) { ask(Grant.LOCATION, true); shot("s-location-3") } }
        page("s-notifications") { ask(Grant.NOTIFICATIONS, false); shot("s-notifications"); device.pressBack() }
        page("s-accessibility") { ask(Grant.ACCESSIBILITY, true); shot("s-accessibility-1"); tap("OSRA Kids", true); shot("s-accessibility-2")
            device.findObject(By.checkable(true)).click(); shot("s-accessibility-3"); device.pressBack(); device.pressBack() }
        page("s-usage") { ask(Grant.USAGE_ACCESS, true); shot("s-usage-1"); if (device.findObject(By.checkable(true)) == null) { tap("OSRA Kids", true); shot("s-usage-2") } }
        page("s-overlay") { ask(Grant.OVERLAY, false); shot("s-overlay-1"); if (device.findObject(By.checkable(true)) == null) { tap("OSRA Kids", true); shot("s-overlay-2") } }
        page("s-battery") { ask(Grant.BATTERY, false); shot("s-battery-1"); tap("Not optimized"); shot("s-battery-2"); tap("All apps"); shot("s-battery-3"); tap("OSRA Kids", true); shot("s-battery-4") }
        page("s-admin") { ask(Grant.DEVICE_ADMIN, false); shot("s-admin"); device.pressBack() }
        page("s-vpn") { ask(Grant.WEB_FILTER, true); shot("s-vpn"); device.pressBack() }
        page("s-dns") { ask(Grant.PRIVATE_DNS, false); shot("s-dns-1"); tap("Private DNS", true); shot("s-dns-2"); device.pressBack() }
        page("s-camera") { pairPage("", scanned = false); tap("Scan QR code"); shot("s-camera"); device.pressBack() }
        page("done") {
            for (op in listOf("GET_USAGE_STATS", "SYSTEM_ALERT_WINDOW", "ACTIVATE_VPN")) shell("cmd appops set $own $op allow")
            for (right in listOf("ACCESS_FINE_LOCATION", "ACCESS_COARSE_LOCATION", "ACCESS_BACKGROUND_LOCATION", "POST_NOTIFICATIONS")) shell("pm grant $own android.permission.$right")
            shell("cmd deviceidle whitelist +$own")
            shell("dpm set-active-admin --user current $own/com.familyshield.agent.security.GuardianAdminReceiver")
            com.familyshield.agent.setup.AppInfoSharing.agree(app, 0)
            com.familyshield.agent.vpn.VpnState.setEnabled(app, true)
            runBlocking { check(entry.agentSettings().savePairing(server.baseUrl, "test-jwt", "test-device-741", "test-child-741", "test-hmac")) }
            EscapeTestSupport.seedParentCode(app)
            SetupCompletionStore.markCompleted(app, "test-device-741")
            open()
            com.familyshield.agent.vpn.FilterVpnService.start(app)
            shell("settings put secure enabled_accessibility_services $own/com.familyshield.agent.services.AccessibilityMonitorService")
            shell("settings put secure accessibility_enabled 1")
            Thread.sleep(6_000)
            val activity = open()
            shot("home-done")
            draw(activity, "showParentSettings", LocationStatus::class.java to LocationStatus.ACTIVE)
            shot("settings-done")
        }
        save("system-report", "Missing (${missing.size}):\n" + missing.joinToString("\n"))
    }

    private fun word(id: Int) = app.createConfigurationContext(
        Configuration(app.resources.configuration).apply { setLocale(Locale.forLanguageTag(language)) },
    ).getString(id)

    private fun page(name: String, step: () -> Unit) {
        runCatching { step() }.onFailure { missing += "$name: ${it.javaClass.simpleName} ${it.message?.take(160)}" }
    }

    private fun pictures(tag: String) {
        language = tag
        device.pressHome()
        shell("cmd locale set-app-locales $own --user current --locales $tag")
        device.waitForIdle()

        var activity = open()
        page("welcome") { see(R.string.setup_welcome_title); keepAll("welcome") }
        val none = OnboardingPolicy.rows(BuildConfig.CAPTURE_NOTIFICATIONS) { false }
        // Each permission page as it comes in the setup: the ones before it are already on.
        for ((i, row) in none.withIndex()) page("step-${row.grant.name.lowercase()}") {
            val rows = none.mapIndexed { k, r -> if (k < i) r.copy(granted = true) else r }
            draw(activity, "showPermissionStep", List::class.java to rows, OnboardingPolicy.Row::class.java to row, Boolean::class.java to true)
            see(row.grant.c05TitleRes)
            keepAll("step-%02d-%s".format(i + 1, row.grant.name.lowercase()))
        }
        for (topic in DisclosureTopic.entries) page("agree-${topic.name.lowercase()}") {
            val agree = EscapeTestSupport.awaitActivityResumed(app, DisclosureActivity::class.java) {
                app.startActivity(
                    Intent(app, DisclosureActivity::class.java).putExtra(DisclosureActivity.EXTRA_TOPIC, topic.name)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
            }
            see(topic.titleRes)
            keepAll("agree-${topic.name.lowercase()}")
            instrumentation.runOnMainSync { agree.finish() }
        }
        page("connect") { activity = pairPage("", scanned = false); see(R.string.c05_pair_title); keepAll("connect") }
        page("scanned") { activity = pairPage("482916", scanned = true); see(R.string.pair_scanned_title); keepAll("scanned") }
        for ((name, text) in listOf("in-use" to R.string.pair_in_use, "declined" to R.string.pair_denied)) page(name) {
            activity = open()
            draw(
                activity, "showC05PairingStep", String::class.java to "", String::class.java to "482916", String::class.java to "",
                com.familyshield.agent.setup.PairQrPayload::class.java to null, String::class.java to word(text),
            )
            see(text)
            keepAll(name)
        }
        page("pin") {
            activity = open()
            draw(activity, "showSetPin")
            see(R.string.pair_pin_title)
            keepAll("pin")
        }
        page("last") {
            draw(activity, "renderC05Agreement", List::class.java to none.map { it.copy(granted = true) }, com.familyshield.agent.network.dto.RuleSetDto::class.java to null)
            see(R.string.c05_agreement_title)
            keepAll("last")
        }
        page("home") {
            runBlocking {
                check(entry.agentSettings().savePairing(server.baseUrl, "test-jwt", "test-device-741", "test-child-741", "test-hmac"))
            }
            EscapeTestSupport.seedParentCode(app)
            SetupCompletionStore.markCompleted(app, "test-device-741")
            activity = open()
            see(R.string.c01_parent_settings, scroll = true)
            device.findObject(By.pkg(own).scrollable(true))?.scroll(Direction.UP, 5f)
            keepAll("home")
        }
        page("parent-settings") {
            draw(activity, "showParentSettings", LocationStatus::class.java to LocationStatus.ACTIVE)
            Thread.sleep(1_500)
            keepAll("parent-settings")
        }
        page("sos") {
            EscapeTestSupport.awaitActivityResumed(app, SosActivity::class.java) {
                app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
            Thread.sleep(1_000)
            keep("sos")
            app.startActivity(Intent(app, SosActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra(SosActivity.EXTRA_DISMISS, true))
        }
        save("report", "Missing (${missing.size}):\n" + missing.joinToString("\n"))
        android.util.Log.i("HelpPictures", "$language missing=$missing")
    }

    private fun pairPage(code: String, scanned: Boolean): Activity {
        val first = open()
        val state = object : SimpleActivityLifecycleCallbacks() {
            override fun onActivityPostSaveInstanceState(activity: Activity, outState: Bundle) {
                if (activity !== first) return
                outState.putBoolean("welcome_completed", true)
                outState.putString("typed_pair_name", " ")
                if (scanned) outState.putString("scanned_pair_qr", com.familyshield.agent.setup.PairQrPayload(code, server.baseUrl).encode())
            }
        }
        app.registerActivityLifecycleCallbacks(state)
        return try {
            EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java) { instrumentation.runOnMainSync { first.recreate() } }
        } finally {
            app.unregisterActivityLifecycleCallbacks(state)
        }
    }

    private fun open(): Activity = EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java, timeoutMs = 12_000L) {
        app.startActivity(Intent(app, PairingActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
    }.also { device.waitForIdle() }

    private fun draw(activity: Activity, name: String, vararg arguments: Pair<Class<*>, Any?>) {
        val function = PairingActivity::class.java.getDeclaredMethod(name, *arguments.map { it.first }.toTypedArray())
        function.isAccessible = true
        instrumentation.runOnMainSync { function.invoke(activity, *arguments.map { it.second }.toTypedArray()) }
    }

    private fun see(id: Int, scroll: Boolean = false) {
        val text = word(id)
        repeat(if (scroll) 5 else 1) {
            if (device.wait(Until.findObject(By.pkg(own).text(text)), if (scroll) 2_000L else 6_000L) != null) return
            if (scroll) device.findObject(By.pkg(own).scrollable(true))?.scroll(Direction.DOWN, 0.8f)
        }
        error("not on the screen: ${EscapeTestSupport.focusSummary(instrumentation)}")
    }

    private fun keepAll(name: String) {
        device.waitForIdle()
        Thread.sleep(500)
        var shot = keep(name)
        for (part in 2..4) {
            val list = device.findObject(By.pkg(own).scrollable(true)) ?: return
            list.scroll(Direction.DOWN, 0.8f)
            device.waitForIdle()
            Thread.sleep(300)
            val next = picture()
            if (next.sameAs(shot)) return
            save("$name-$part", next)
            shot = next
        }
    }

    private fun keep(name: String) = picture().also { save(name, it) }

    private fun picture(): Bitmap = checkNotNull(instrumentation.getUiAutomation(android.app.UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES).takeScreenshot()).copy(Bitmap.Config.ARGB_8888, false)

    private fun folder() = File(checkNotNull(InstrumentationRegistry.getArguments().getString("additionalTestOutputDir"))).apply { mkdirs() }

    private fun save(name: String, picture: Bitmap) =
        File(folder(), "setup-$language-$name.png").outputStream().use { picture.compress(Bitmap.CompressFormat.PNG, 100, it) }

    private fun save(name: String, text: String) = File(folder(), "setup-$language-$name.txt").writeText(text)

    private fun shell(command: String) = EscapeTestSupport.runShell(instrumentation, command)
}
