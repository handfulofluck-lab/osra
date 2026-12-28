package com.familyshield.agent.escape

import android.app.Application
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.work.CoroutineWorker
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequest
import androidx.work.OutOfQuotaPolicy
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.workDataOf
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.security.PendingProtectionRemoved
import com.familyshield.agent.security.ProtectionRemovedWorker
import com.familyshield.agent.security.TamperAlertWorker
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.setup.SetupCompletionStore
import dagger.hilt.android.EntryPointAccessors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/** Alert jobs use the same rule as SOS jobs on older Android versions: a new job and a stored one each arrive once. */
@RunWith(AndroidJUnit4::class)
class AlertJobsInstrumentedTest {

    private val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as Application
    private val settings = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java).agentSettings()
    private val type = TamperAlertWorker.TYPE_LOCATION_DISABLED
    private val at = System.currentTimeMillis()
    private lateinit var server: LocalRulesServer

    @Before
    fun setUp() {
        // Without this the phone rightly reports its own notifications as off, and that is an alert too (#442).
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        EscapeTestSupport.runShell(instrumentation, "pm grant ${app.packageName} android.permission.POST_NOTIFICATIONS")
        server = LocalRulesServer()
        EscapeTestSupport.seedParentCode(app)
        assertTrue(runBlocking { settings.savePairing(server.baseUrl, "test-jwt", DEVICE_ID, "test-child-alert-jobs", "test-hmac") })
        SetupCompletionStore.markCompleted(app, DEVICE_ID)
    }

    @After
    fun tearDown() {
        ProtectionRemovedWorker.cancel(app)
        WorkManager.getInstance(app).cancelUniqueWork(alertName)
        TamperState.clearPendingProtectionRemoved(app)
        runBlocking { settings.clearPairing() }
        EscapeTestSupport.clearParentCodeAndGrace(app)
        server.close()
    }

    @Test
    fun aNewAlertArrivesOnce() {
        TamperAlertWorker.enqueue(app, type, eventAtMs = at)
        arrivesOnce(alertName, "/v1/alerts")
    }

    @Test
    fun aStoredAlertArrivesOnce() {
        store(TamperAlertWorker::class.java, alertName, workDataOf("type" to type, "event_at_ms" to at, "origin_device_id" to DEVICE_ID))
        arrivesOnce(alertName, "/v1/alerts")
    }

    @Test
    fun aNewNoticeArrivesOnce() {
        ProtectionRemovedWorker.enqueue(app, notice())
        arrivesOnce(ProtectionRemovedWorker.UNIQUE_WORK_NAME, "/v1/devices/$DEVICE_ID/")
    }

    @Test
    fun aStoredNoticeArrivesOnce() {
        TamperState.setPendingProtectionRemoved(app, notice())
        store(ProtectionRemovedWorker::class.java, ProtectionRemovedWorker.UNIQUE_WORK_NAME, Data.EMPTY)
        arrivesOnce(ProtectionRemovedWorker.UNIQUE_WORK_NAME, "/v1/devices/$DEVICE_ID/")
    }

    @Test
    fun aSavedNoticeWithoutAJobArrivesOnce() {
        TamperState.setPendingProtectionRemoved(app, notice())
        repeat(2) { ProtectionRemovedWorker.enqueueIfSaved(app) }
        arrivesOnce(ProtectionRemovedWorker.UNIQUE_WORK_NAME, "/v1/devices/$DEVICE_ID/")
        val sent = noticeJobs()
        ProtectionRemovedWorker.enqueueIfSaved(app)
        assertEquals("nothing is saved any more, so there is no new job", sent, noticeJobs())
    }

    @Test
    fun aSavedNoticeKeepsTheJobThatWaits() {
        TamperState.setPendingProtectionRemoved(app, notice())
        val waiting = OneTimeWorkRequest.Builder(ProtectionRemovedWorker::class.java).setInitialDelay(10L, TimeUnit.SECONDS).build()
        WorkManager.getInstance(app)
            .enqueueUniqueWork(ProtectionRemovedWorker.UNIQUE_WORK_NAME, ExistingWorkPolicy.REPLACE, waiting).result.get()
        repeat(2) { ProtectionRemovedWorker.enqueueIfSaved(app) }
        assertEquals("the same job", listOf(waiting.id), noticeJobs())
        arrivesOnce(ProtectionRemovedWorker.UNIQUE_WORK_NAME, "/v1/devices/$DEVICE_ID/")
        assertEquals("still the same job", listOf(waiting.id), noticeJobs())
    }

    @Test
    fun aSavedNoticeOfAnotherPairingIsNotSent() {
        TamperState.setPendingProtectionRemoved(app, notice().copy(enrollmentKey = "another-pairing"))
        ProtectionRemovedWorker.enqueueIfSaved(app)
        arrives(ProtectionRemovedWorker.UNIQUE_WORK_NAME, "/protection-removed", times = 0)
        assertEquals("it is no longer saved", null, TamperState.pendingProtectionRemoved(app))
    }

    @Test
    fun nothingSavedQueuesNothing() {
        TamperState.clearPendingProtectionRemoved(app)
        val before = noticeJobs()
        ProtectionRemovedWorker.enqueueIfSaved(app)
        assertEquals("no new job", before, noticeJobs())
    }

    private fun noticeJobs() =
        WorkManager.getInstance(app).getWorkInfosForUniqueWork(ProtectionRemovedWorker.UNIQUE_WORK_NAME).get().map { it.id }

    private val alertName = TamperAlertWorker.uniqueWorkName(type, TamperAlertWorker.workNameInstant(type, at, 0L))

    private fun notice() = PendingProtectionRemoved(
        atMs = at,
        enrollmentKey = requireNotNull(settings.durableEnrollmentKeySync()),
        deviceId = DEVICE_ID,
    )

    /** A stored job keeps the rule it was stored with. */
    private fun store(worker: Class<out CoroutineWorker>, name: String, data: Data) {
        val request = OneTimeWorkRequest.Builder(worker)
            .setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
            .setInputData(data)
            .build()
        WorkManager.getInstance(app).enqueueUniqueWork(name, ExistingWorkPolicy.REPLACE, request)
    }

    private fun arrivesOnce(name: String, path: String) = arrives(name, path, times = 1)

    private fun arrives(name: String, path: String, times: Int) {
        val until = SystemClock.elapsedRealtime() + 30_000L
        var states = emptyList<WorkInfo.State>()
        while (SystemClock.elapsedRealtime() < until) {
            states = WorkManager.getInstance(app).getWorkInfosForUniqueWork(name).get().map { it.state }
            if (states.isNotEmpty() && states.all { it.isFinished }) break
            SystemClock.sleep(100L)
        }
        assertEquals("the job", listOf(WorkInfo.State.SUCCEEDED), states)
        SystemClock.sleep(3_000L)
        val arrived = server.posts.filter { path in it && "telemetry" !in it }
        assertEquals("arrived: $arrived", times, arrived.size)
    }

    private companion object {
        const val DEVICE_ID = "test-device-alert-jobs"
    }
}
