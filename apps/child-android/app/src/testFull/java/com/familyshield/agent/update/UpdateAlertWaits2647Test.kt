package com.familyshield.agent.update

import android.app.Application
import android.content.Context
import androidx.work.Configuration
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.impl.WorkManagerImpl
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

/** #2647: the parent hears "update needed" after an hour, or at once when the child can't tap. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class UpdateAlertWaits2647Test {

    private val context: Context = RuntimeEnvironment.getApplication()
    private val state = FullUpdateState(context)

    @Before
    fun setUp() {
        // The jobs are stored and never run.
        WorkManagerImpl.setDelegate(
            WorkManagerImpl(context, Configuration.Builder().setExecutor { }.setTaskExecutor(Executors.newSingleThreadExecutor()).build()),
        )
    }

    @After
    fun tearDown() = WorkManagerImpl.setDelegate(null)

    // Mutants: wait for every reason; wait for none.
    @Test
    fun `an hour only where the child can tap`() {
        assertEquals(3_600_000L, FullUpdateResultPolicy.blockedAlertWaitMs(FullUpdateResultPolicy.REASON_SYSTEM_BLOCKED))
        assertEquals(0L, FullUpdateResultPolicy.blockedAlertWaitMs(FullUpdateResultPolicy.REASON_NOTIFICATIONS_BLOCKED))
        assertEquals(0L, FullUpdateResultPolicy.blockedAlertWaitMs(FullUpdateResultPolicy.REASON_VERIFICATION_REFUSED))
    }

    // Mutant: alert although the build is in.
    @Test
    fun `after the hour only an update that still waits is told`() {
        assertTrue(FullUpdateResultPolicy.blockedAlertStillNeeded(3355L, 3334L))
        assertFalse(FullUpdateResultPolicy.blockedAlertStillNeeded(3355L, 3355L))
        assertFalse(FullUpdateResultPolicy.blockedAlertStillNeeded(3355L, 3400L))
    }

    // Mutant: let the child's no silence the planned alert.
    @Test
    fun `the child's no does not end the planned alert`() {
        assertTrue(state.claimBlockedAlert("enroll-1", 3355L))
        state.startBlockedAlertWait("enroll-1", 3355L)
        assertTrue(state.claimDeclinedAlert(3355L))
        assertTrue(state.endBlockedAlertWait("enroll-1", 3355L))
        assertTrue("the next pairing", state.claimBlockedAlert("enroll-2", 3355L))
        val path = "src/full/java/com/familyshield/agent/update/UpdateDeclinedNotifier.kt"
        val worker = listOf(File(path), File("app/$path")).first(File::isFile).readText().substringAfter("class UpdateBlockedAlertWorker(")
        assertFalse(worker.contains("declined", ignoreCase = true))
    }

    // Mutants: end another pairing's or build's wait; end the same wait twice.
    @Test
    fun `a wait ends once, for its own pairing and build`() {
        assertFalse(state.endBlockedAlertWait("enroll-1", 3355L))
        assertTrue(state.claimBlockedAlert("enroll-1", 3355L))
        state.startBlockedAlertWait("enroll-1", 3355L)
        assertFalse(state.endBlockedAlertWait("enroll-2", 3355L))
        assertFalse(state.endBlockedAlertWait("enroll-1", 3356L))
        assertTrue(state.endBlockedAlertWait("enroll-1", 3355L))
        assertFalse(state.endBlockedAlertWait("enroll-1", 3355L))
        assertFalse("still one alert for each build", state.claimBlockedAlert("enroll-1", 3355L))
    }

    // Mutant: enqueue without the delay, or start the hour again at the next check.
    @Test
    fun `the planned alert is one job and keeps its hour`() {
        val reason = FullUpdateResultPolicy.REASON_SYSTEM_BLOCKED
        fun jobs() = WorkManager.getInstance(context)
            .getWorkInfosForUniqueWork(FullUpdateResultPolicy.blockedWorkName("enroll-1", 3355L)).get()
        UpdateBlockedAlertWorker.enqueue(context, "enroll-1", 3355L, reason, FullUpdateResultPolicy.blockedAlertWaitMs(reason))
        val first = jobs().single()
        assertEquals(WorkInfo.State.ENQUEUED, first.state)
        assertEquals(3_600_000L, first.initialDelayMillis)
        UpdateBlockedAlertWorker.enqueue(context, "enroll-1", 3355L, reason, FullUpdateResultPolicy.blockedAlertWaitMs(reason))
        assertEquals(first.id, jobs().single().id)
    }

    // Mutants: send at once although the hour runs; ignore Play Protect's no while it runs; never look again after it.
    @Test
    fun `the notifier waits, and a real block ends the wait`() {
        val path = "src/full/java/com/familyshield/agent/update/UpdateDeclinedNotifier.kt"
        val source = listOf(File(path), File("app/$path")).first(File::isFile).readText()
        val report = source.substringAfter("fun reportBlocked(").substringBefore("internal suspend fun deliverForEnrollment")
        val plan = report.indexOf("reason, waitMs)")
        val end = report.indexOf("if (waitMs > 0L || !state.endBlockedAlertWait(")
        val cancel = report.indexOf("UpdateBlockedAlertWorker.cancel(")
        val send = report.indexOf("scope.launch")
        assertTrue("$plan $end $cancel $send", plan in 0 until end && end < cancel && cancel < send)
        val worker = source.substringAfter("class UpdateBlockedAlertWorker(").substringBefore("companion object")
        val look = worker.indexOf("blockedAlertStillNeeded(")
        assertTrue(look in 0 until worker.indexOf("UpdateBlockedNotifier.postForEnrollment("))
    }
}
