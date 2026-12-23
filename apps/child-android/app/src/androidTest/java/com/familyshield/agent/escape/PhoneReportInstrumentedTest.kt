package com.familyshield.agent.escape

import android.app.Application
import android.content.ContentResolver
import android.content.ContextWrapper
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.familyshield.agent.capabilities.CapabilityReporter
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.telemetry.UsageReporter
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * The regular phone report leaves the phone. Only a real Android answers this: from 3 to 23 Dec 2026 the Play build asked
 * `canRequestPackageInstalls()`, Android threw a SecurityException, and no report was sent, while every JVM test passed.
 *
 * Mutants: ask for that permission on the Play build again (`GrantChecks`, INSTALL_UPDATES), and the first test finds no
 * permissions in the report. Take the catch out of `CapabilityReporter.report`, and the second one fails.
 */
@RunWith(AndroidJUnit4::class)
class PhoneReportInstrumentedTest {

    private val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as Application
    private val entry = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java)
    private lateinit var server: LocalRulesServer

    @Before
    fun setUp() {
        server = LocalRulesServer()
        runBlocking {
            assertTrue(entry.agentSettings().savePairing(server.baseUrl, "test-jwt-report", "test-device-report", "test-child-report"))
        }
    }

    @After
    fun tearDown() {
        server.close()
    }

    @Test
    fun theRegularReportIsSentWithEveryPermissionInIt() {
        runBlocking { entry.usageReporter().aggregateAndUpload() }

        val report = server.telemetryBodies.lastOrNull() ?: throw AssertionError("no report was sent")
        for (part in listOf("\"batteryPct\":", "\"flavour\":\"play\"", "\"accessibility\":", "\"usage_access\":", "\"location\":")) {
            assertTrue("$part is in the report: $report", report.contains(part))
        }
    }

    @Test
    fun aFailedCheckLeavesOutOnlyThePermissions() {
        server.rulesJsonBody = """{"id":"rules-report","rulesVersion":$RULES_VERSION,"childId":"test-child-report",""" +
            """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},"appRules":[]}"""
        assertEquals(RULES_VERSION, runBlocking { entry.ruleRepository().refresh() }?.rulesVersion)
        val refusing = object : ContextWrapper(app) {
            override fun getContentResolver(): ContentResolver = throw SecurityException("refused for this test")
        }
        val capabilities = CapabilityReporter(refusing, entry.deviceAdminManager(), entry.blocklistStore(), entry.ruleRepository())
        assertThrows("the check really fails", SecurityException::class.java) { capabilities.facts() }
        assertNull("nothing is claimed about the permissions", capabilities.report())

        val reporter = UsageReporter(
            app, entry.database(), entry.apiService(), entry.agentSettings(), entry.ruleRepository(), entry.consentState(), capabilities,
        )
        runBlocking { reporter.aggregateAndUpload() }

        val report = server.telemetryBodies.firstOrNull { !it.contains("\"capabilities\"") }
            ?: throw AssertionError("no report without permissions was sent: ${server.telemetryBodies}")
        for (part in listOf("\"batteryPct\":", "\"totalMinutes\":", "\"locationGrant\":", "\"appliedRulesVersion\":$RULES_VERSION")) {
            assertTrue("$part is in the report: $report", report.contains(part))
        }
    }

    private companion object {
        const val RULES_VERSION = 442
    }
}
