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

    // Mutants: alert although the build is in; alert twice after the child's no; let that no silence Play Protect.
    @Test
    fun `after the hour only an update that still waits is told, and only once`() {
        val waits = FullUpdateResultPolicy.REASON_SYSTEM_BLOCKED
        assertTrue(FullUpdateResultPolicy.blockedAlertStillNeeded(waits, 3355L, 3334L, 0L))
        assertTrue("the no was to an older build", FullUpdateResultPolicy.blockedAlertStillNeeded(waits, 3355L, 3334L, 3334L))
        assertFalse(FullUpdateResultPolicy.blockedAlertStillNeeded(waits, 3355L, 3355L, 0L))
        assertFalse(FullUpdateResultPolicy.blockedAlertStillNeeded(waits, 3355L, 3400L, 0L))
        assertFalse(FullUpdateResultPolicy.blockedAlertStillNeeded(waits, 3355L, 3334L, 3355L))
        val refused = FullUpdateResultPolicy.REASON_VERIFICATION_REFUSED
        assertTrue(FullUpdateResultPolicy.blockedAlertStillNeeded(refused, 3355L, 3334L, 3355L))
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
