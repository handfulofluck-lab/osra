package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import android.content.ContentResolver
import android.content.ContextWrapper
import android.content.Intent
import android.os.Bundle
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.R
import com.familyshield.agent.capabilities.CapabilitiesPolicy
import com.familyshield.agent.capabilities.CapabilityReporter
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.security.SecureStore
import com.familyshield.agent.setup.PairingActivity
import com.familyshield.agent.telemetry.UsageReporter
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * What the Play build really sends: its regular report and its pairing request. Only a real Android answers this: from 3 to
 * 23 Dec 2026 the Play build asked `canRequestPackageInstalls()`, Android threw a SecurityException, and no report was
 * sent, while every JVM test passed.
 *
 * Mutants: ask for that permission on the Play build again (`GrantChecks`, INSTALL_UPDATES), and the first and third test
 * find no permissions. Take the catch out of `CapabilityReporter.report`, and the second one fails.
 *
 * A failure names the fields that differ and never prints a request.
 */
@RunWith(AndroidJUnit4::class)
class PhoneReportInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app = instrumentation.targetContext.applicationContext as Application
    private val entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
    private lateinit var device: UiDevice
    private lateinit var server: LocalRulesServer
    private var screen: Activity? = null

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
        server = LocalRulesServer()
    }

    @After
    fun tearDown() {
        screen?.let { open -> instrumentation.runOnMainSync { open.finish() } }
        runCatching { runBlocking { entry.agentSettings().clearPairing() } }
        server.close()
        device.pressHome()
        device.waitForIdle()
    }

    @Test
    fun theRegularReportIsSentWithEveryPermissionInIt() {
        savePairing()
        runBlocking { entry.usageReporter().aggregateAndUpload() }

        val report = JSONObject(server.telemetryBodies.lastOrNull() ?: throw AssertionError("no report was sent"))
        assertNoneDiffer(listOf("batteryPct" to (report.opt("batteryPct") is Int)) + playBuildFields(report))
    }

    @Test
    fun aFailedCheckLeavesOutOnlyThePermissions() {
        savePairing()
        server.rulesJsonBody = """{"id":"rules-report","rulesVersion":$RULES_VERSION,"childId":"test-child-report",""" +
            """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},"appRules":[]}"""
        assertEquals(RULES_VERSION, runBlocking { entry.ruleRepository().refresh() }?.rulesVersion)
        val refusing = object : ContextWrapper(app) {
            override fun getContentResolver(): ContentResolver = throw SecurityException("refused for this test")
        }
        val capabilities = CapabilityReporter(
            refusing, entry.deviceAdminManager(), entry.blocklistStore(), entry.ruleRepository(), SecureStore(app),
        )
        assertThrows("the check really fails", SecurityException::class.java) { capabilities.facts() }
        assertNull("nothing is claimed about the permissions", capabilities.report())

        val reporter = UsageReporter(
            app, entry.database(), entry.apiService(), entry.agentSettings(), entry.ruleRepository(), entry.consentState(), capabilities,
        )
        runBlocking { reporter.aggregateAndUpload() }

        // The app's own workers may report in the same moment, always with permissions; this one has none.
        val report = server.telemetryBodies.map { JSONObject(it) }.firstOrNull { !it.has("capabilities") }
            ?: throw AssertionError("no report without the field capabilities was sent (${server.telemetryBodies.size} others)")
        assertNoneDiffer(
            listOf(
                "batteryPct" to (report.opt("batteryPct") is Int),
                "totalMinutes" to (report.opt("totalMinutes") is Int),
                "locationGrant" to (report.opt("locationGrant") in listOf("background", "while_in_use", "none")),
                "appliedRulesVersion" to (report.opt("appliedRulesVersion") == RULES_VERSION),
            ),
        )
    }

    /**
     * A new phone pairs through the real screen. The address and the code come back the way they do after a rotation, in
     * the state Android saves for the screen, so the test needs neither the setup steps before the form nor a hook in the
     * app. The Connect button, the request, the parent's Allow and the saved pairing are the app's own.
     */
    @Test
    fun aNewPhonePairsWithACode() {
        runBlocking { entry.agentSettings().clearPairing() }
        EscapeTestSupport.clearParentCodeAndGrace(app)
        val first = EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java) {
            app.startActivity(
                Intent(app, PairingActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
            )
        }
        val typed = object : SimpleActivityLifecycleCallbacks() {
            override fun onActivityPostSaveInstanceState(activity: Activity, outState: Bundle) {
                if (activity !== first) return
                outState.putString("typed_pair_server", server.baseUrl)
                outState.putString("typed_pair_code", CODE)
            }
        }
        app.registerActivityLifecycleCallbacks(typed)
        try {
            screen = EscapeTestSupport.awaitActivityResumed(app, PairingActivity::class.java) {
                instrumentation.runOnMainSync { first.recreate() }
            }
        } finally {
            app.unregisterActivityLifecycleCallbacks(typed)
        }
        val connect = device.wait(
            Until.findObject(By.pkg(app.packageName).text(app.getString(R.string.c05_pair_connect))),
            EscapeTestSupport.DEFAULT_TIMEOUT_MS,
        )
        assertNotNull("the code form is open (focus: ${EscapeTestSupport.focusSummary(instrumentation)})", connect)
        connect!!.click()

        // The PIN step is the app's own next screen once the pairing is saved.
        val pinStep = device.wait(
            Until.hasObject(By.pkg(app.packageName).text(app.getString(R.string.pair_pin_body))),
            EscapeTestSupport.DEFAULT_TIMEOUT_MS,
        )
        val request = JSONObject(server.pairingBodies.firstOrNull() ?: throw AssertionError("no pairing request was sent"))
        assertNoneDiffer(
            listOf("code" to (request.opt("code") == CODE), "platform" to (request.opt("platform") == "android")) +
                playBuildFields(request),
        )
        assertTrue("the next step opens (focus: ${EscapeTestSupport.focusSummary(instrumentation)})", pinStep)
        assertEquals("the phone is paired", LocalRulesServer.PAIRED_DEVICE_ID, runBlocking { entry.agentSettings().deviceId() })
        assertEquals("one request for one tap", 1, server.pairingBodies.size)
    }

    private fun savePairing() = runBlocking {
        assertTrue(entry.agentSettings().savePairing(server.baseUrl, "test-jwt-report", "test-device-report", "test-child-report", "test-hmac"))
    }

    /** The build names itself and lists exactly the permissions the Play build knows, each with a real answer. */
    private fun playBuildFields(body: JSONObject): List<Pair<String, Boolean>> {
        val client = body.optJSONObject("capabilities")?.optJSONObject("client")
        val grants = body.optJSONObject("capabilities")?.optJSONObject("grants")
        val sent = grants?.keys()?.asSequence()?.toSet().orEmpty()
        val answers = listOf(CapabilitiesPolicy.GRANTED, CapabilitiesPolicy.MISSING)
        return listOf(
            "capabilities.client.flavour" to (client?.opt("flavour") == "play"),
            "capabilities.client.build" to (client?.opt("build") == BuildConfig.VERSION_CODE),
        ) +
            (sent - PLAY_GRANTS - "notification_listener").map { "capabilities.grants.$it (not expected)" to false } +
            PLAY_GRANTS.map { "capabilities.grants.$it" to (grants?.opt(it) in answers) } +
            ("capabilities.grants.notification_listener" to
                (grants?.opt("notification_listener") == CapabilitiesPolicy.NOT_APPLICABLE))
    }

    private fun assertNoneDiffer(fields: List<Pair<String, Boolean>>) {
        assertEquals("fields that differ", emptyList<String>(), fields.filterNot { it.second }.map { it.first })
    }

    private companion object {
        const val RULES_VERSION = 442
        const val CODE = "442442"

        /** Written out, not taken from the app: no `install_updates`, which only the Full build may ask for. */
        val PLAY_GRANTS = setOf(
            "accessibility", "usage_access", "overlay", "device_admin", "web_filter", "location", "private_dns", "battery",
            "usb_debugging",
            // #1374: the child's notice, so that the parent sees what still waits for it.
            "child_notice",
        )
    }
}
