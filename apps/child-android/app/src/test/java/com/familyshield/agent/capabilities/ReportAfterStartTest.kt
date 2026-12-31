package com.familyshield.agent.capabilities

import android.app.Application
import android.content.Context
import android.provider.Settings
import androidx.work.Configuration
import androidx.work.WorkManager
import androidx.work.impl.WorkManagerImpl
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.setup.AccessibilityBindingState.DISABLED
import com.familyshield.agent.setup.AccessibilityBindingState.ENABLED_AND_BOUND
import com.familyshield.agent.setup.AccessibilityBindingState.ENABLED_BUT_NOT_BOUND
import java.io.File
import java.util.concurrent.Executors
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** #2647: "accessibility is missing" is not said while Android is still connecting the service after a start. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class ReportAfterStartTest {

    private val context: Context = RuntimeEnvironment.getApplication()

    @Before
    fun setUp() {
        // The jobs are stored and never run.
        WorkManagerImpl.setDelegate(
            WorkManagerImpl(context, Configuration.Builder().setExecutor { }.setTaskExecutor(Executors.newSingleThreadExecutor()).build()),
        )
        AccessibilityMonitorService.isRunning = false
    }

    @After
    fun tearDown() {
        AccessibilityMonitorService.isRunning = false
        WorkManagerImpl.setDelegate(null)
    }

    private fun switchOn(on: Boolean) {
        val service = "${context.packageName}/${AccessibilityMonitorService::class.java.name}"
        Settings.Secure.putString(context.contentResolver, Settings.Secure.ACCESSIBILITY_ENABLED, if (on) "1" else "0")
        Settings.Secure.putString(context.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES, if (on) service else "")
    }

    private fun planned() = WorkManager.getInstance(context).getWorkInfosForUniqueWork(ReportAfterStartWorker.NAME).get()

    // Mutants: wait also when the switch is off; wait for ever; wait again after a clock that went back.
    @Test
    fun `only a switch that is on without its service waits, and at most two minutes`() {
        assertEquals(120_000L, ReportAfterStartPolicy.remainingWaitMs(ENABLED_BUT_NOT_BOUND, 0L))
        assertEquals(118_800L, ReportAfterStartPolicy.remainingWaitMs(ENABLED_BUT_NOT_BOUND, 1_200L))
        assertEquals(1L, ReportAfterStartPolicy.remainingWaitMs(ENABLED_BUT_NOT_BOUND, 119_999L))
        assertEquals(0L, ReportAfterStartPolicy.remainingWaitMs(ENABLED_BUT_NOT_BOUND, 120_000L))
        assertEquals(0L, ReportAfterStartPolicy.remainingWaitMs(ENABLED_BUT_NOT_BOUND, 9_000_000L))
        assertEquals(120_000L, ReportAfterStartPolicy.remainingWaitMs(ENABLED_BUT_NOT_BOUND, -5L))
        for (state in listOf(DISABLED, ENABLED_AND_BOUND)) assertEquals(0L, ReportAfterStartPolicy.remainingWaitMs(state, 0L))
    }

    // Mutants: hold back without a planned report; replace the planned one at every start.
    @Test
    fun `a report that is held back is planned once and not pushed away`() {
        switchOn(true)
        assertTrue(ReportAfterStartWorker.holdsBack(context))
        val first = planned().single()
        assertTrue(ReportAfterStartWorker.holdsBack(context))
        assertEquals(first.id, planned().single().id)
    }

    @Test
    fun `a switch that is off is reported at once`() {
        switchOn(false)
        assertFalse(ReportAfterStartWorker.holdsBack(context))
        assertTrue(planned().isEmpty())
    }

    // Mutant: the planned report waits too, so a phone that keeps ending OSRA never tells.
    @Test
    fun `the planned report goes out whatever it says`() {
        val worker = source("capabilities/ReportAfterStart.kt")
        assertTrue(worker.contains(".reportCapabilities(waitAfterStart = false)"))
        val reporter = source("telemetry/UsageReporter.kt")
        assertTrue(reporter.contains("capabilities.report(waitAfterStart)"))
        assertTrue(source("capabilities/CapabilityReporter.kt").contains("if (waitAfterStart && ReportAfterStartWorker.holdsBack(context)) null else"))
    }

    // The two minutes begin with the first unlock only as long as nothing of OSRA runs before it.
    @Test
    fun `nothing of OSRA starts before the first unlock`() {
        val manifest = listOf("src/main/AndroidManifest.xml", "app/src/main/AndroidManifest.xml").map(::File).first(File::isFile)
        assertFalse(manifest.readText().contains("directBootAware"))
    }

    private fun source(path: String) = listOf("src/main/java", "app/src/main/java")
        .map { File(it, "com/familyshield/agent/$path") }.first(File::isFile).readText()
}
