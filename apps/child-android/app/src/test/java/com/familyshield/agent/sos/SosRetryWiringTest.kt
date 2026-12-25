package com.familyshield.agent.sos

import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1405: the wiring a JVM test cannot start (an Activity with FusedLocation). [SosDeliveryPolicyTest] holds
 * the decision; this row holds that `sendSos` actually uses it and sends one stable AlertDto per tap.
 *
 * Faults it catches: dropping `dedupeKey` (a retry pages twice), reverting to a single `runCatching` post
 * (a shed 503 is lost), or retrying without the policy's bound.
 */
class SosRetryWiringTest {

    private val source = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosActivity.kt")
    private val sendSos = source
        .substringAfter("private fun sendSos(", missingDelimiterValue = "")
        .substringBefore("private suspend fun lastKnownFix()", missingDelimiterValue = "")

    private val deliver = source
        .substringAfter("private suspend fun deliver(")
        .substringBefore("private suspend fun lastKnownFix()")

    @Test
    fun `sendSos sends one identity for every retry of the tap`() {
        assertTrue(sendSos.isNotEmpty())
        assertTrue(
            "the AlertDto carries a stable dedupe key derived from device and tap time",
            sendSos.contains("dedupeKey = SosDeliveryPolicy.dedupeKey(deviceId, sentAtMs)"),
        )
        assertTrue(
            "one AlertDto is built before the attempt loop",
            sendSos.indexOf("val alert = alertFor(press, fix)") in 0 until sendSos.indexOf("while (true)"),
        )
        assertTrue("the time is the time of the press", sendSos.contains("val sentAtMs = press.atMs"))
        assertTrue(
            "#1507: the tap time rides in the metadata, with or without a fix",
            sendSos.contains("SosDeliveryPolicy.tappedAtMetadata(sentAtMs)"),
        )
    }

    @Test
    fun `sendSos retries only through the policy`() {
        assertTrue(deliver.contains("SosDeliveryPolicy.isRetryableStatus(err.code())"))
        assertTrue(deliver.contains("SosDeliveryPolicy.retryDelayMs(attempt)"))
        assertTrue(deliver.contains("SosDeliveryPolicy.MAX_ATTEMPTS"))
        assertTrue(
            "an IOException is retried and any other exception is terminal",
            deliver.contains("is java.io.IOException -> true") && deliver.contains("else -> false"),
        )
        assertTrue("the loop exists rather than one fire-and-forget post", deliver.contains("while (true)"))
    }

    @Test
    fun `sendSos persists the SOS before the first try and stops the queue on success (#1507)`() {
        val enqueueAt = deliver.indexOf("var queued = SosRetryWorker.enqueue(applicationContext, alert, sentAtMs, delivery)")
        val loopAt = deliver.indexOf("while (true)")
        assertTrue("the queue is filled before the fast tries", enqueueAt in 0 until loopAt)
        val successBlock = deliver.substringAfter("api.postInternalAlert(alert)").substringBefore("return")
        assertTrue(
            "a fast-try success cancels this tap's queue",
            successBlock.contains("SosRetryWorker.cancel(applicationContext, alert.dedupeKey)"),
        )
        assertTrue(
            "an unconfirmed first enqueue is tried again before the activity lets go",
            deliver.contains("if (!queued) queued = SosRetryWorker.enqueue(applicationContext, alert, sentAtMs, delivery)"),
        )
    }

    @Test
    fun `the worker keeps one identity and chains its own capped gaps (#1507)`() {
        val worker = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosRetryWorker.kt")
        assertTrue("posts the decoded alert unchanged", worker.contains("api.postInternalAlert(queued.alert)"))
        assertTrue("the gap comes from the policy", worker.contains("SosDeliveryPolicy.persistentDelayMs("))
        assertTrue("the day-long cap is checked", worker.contains("SosDeliveryPolicy.shouldKeepRetrying(now, queued.tappedAtMs)"))
        assertTrue("durable attempts do not depend on JobScheduler connectivity",
            !worker.contains("setRequiredNetworkType("))
        assertTrue("the reconnect work is expedited where supported",
            worker.contains("request.setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)"))
        assertTrue("a failed reconnect attempt leaves the durable retry chain alone",
            worker.contains("if (reconnect) return Result.success()"))
        assertTrue("one tag per tap so a success cancels any link", worker.contains(".addTag(tagFor(key))"))
        assertTrue("a double enqueue of one link is a no-op", worker.contains("ExistingWorkPolicy.KEEP"))
        assertTrue("every enqueue is awaited (Codex review)", worker.contains(".await()"))
        assertTrue("the run ends through SosQueueStep", worker.contains("SosQueueStep.afterAttempt(outcome)"))
        assertTrue(
            "Result.retry is only the re-run when the successor could not be queued",
            worker.contains("SosQueueStep.Next.RERUN_THIS_ATTEMPT -> {") &&
                worker.split("Result.retry()").size == 2,
        )
        assertTrue("the re-run backoff is short and linear", worker.contains("BackoffPolicy.LINEAR"))
        assertTrue("cancellation is rethrown, never swallowed as a failure", worker.contains("throw err"))
    }

    @Test
    fun `a second SOS launch starts a fresh countdown and shows the current delivery status`() {
        val resumed = source.substringAfter("override fun onNewIntent").substringBefore("private fun sendSos")
        assertTrue(resumed.contains("closeSos()"))
        assertTrue(resumed.contains("startCountdown()"))
        val countdown = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosCountdown.kt")
        assertTrue("every press has its own status", countdown.contains("val progress = SosDeliveryProgress()"))
        assertTrue(countdown.contains("machine.restart(SystemClock.elapsedRealtime())"))
        assertTrue("a press during the countdown changes nothing", countdown.contains("press?.takeIf { isCounting }?.let { return it }"))
        assertTrue(source.contains("Status.DELIVERED -> R.string.sos_sent_title"))
        assertTrue(source.contains("Status.QUEUED -> R.string.sos_queued_title"))
        assertTrue(source.contains("Status.FAILED -> R.string.sos_failed_title"))
        assertTrue(source.contains("Status.SENDING -> R.string.sos_sending_title"))
        assertTrue(deliver.indexOf("api.postInternalAlert(alert)") < deliver.indexOf("delivery.delivered()"))
    }

    @Test
    fun `the countdown belongs to the app, and the press is saved before it`() {
        // Mutant: a countdown in the screen ends with the screen, and then nothing is sent.
        val countdown = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosCountdown.kt")
        assertTrue(source.contains("SosCountdown.state.collectAsState()"))
        assertTrue("the screen has no ticker of its own", !source.contains("LaunchedEffect") && !source.contains(".tick("))
        val start = countdown.substringAfter("fun start(").substringBefore("fun cancel(")
        assertTrue(start.indexOf("SosRetryWorker.hold(") in 0 until start.indexOf("machine.tick("))
        assertTrue("the press is on disk before the five seconds begin", start.indexOf("written.await()") in 0 until start.indexOf("machine.restart("))
        val store = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosPendingStore.kt")
        assertTrue(store.contains("editor.commit()") && !store.contains(".apply()"))
        val cancel = countdown.substringAfter("fun cancel(").substringBefore("fun reset(")
        assertTrue("a late save can't bring a cancelled press back", cancel.indexOf("cancelAndJoin()") in 0 until cancel.indexOf("SosRetryWorker.forget("))
        assertTrue("a saved press waits longer than the countdown",
            SosDeliveryPolicy.PERSISTENT_FIRST_DELAY_MS > SosStateMachine.DEFAULT_COUNTDOWN_MS)
        // Mutant: watching for a network at the press would send at once, before the child can cancel.
        val hold = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosRetryWorker.kt")
            .substringAfter("suspend fun hold(").substringBefore("fun forget(")
        assertTrue(!hold.contains("SosReconnect"))
    }

    @Test
    fun `cancel wins until the alert leaves, and never after it`() {
        val early = SosCountdown.Press(1L)
        assertTrue(early.cancel())
        assertTrue("a cancelled press is not sent", !early.leave())
        val late = SosCountdown.Press(1L)
        assertTrue(late.leave())
        assertTrue("a sent press is not cancelled", !late.cancel())
        assertTrue(sendSos.indexOf("press.leave()") in 0 until sendSos.indexOf("SosRetryWorker.enqueue("))
        val unpair = sourceFile("app/src/main/java/com/familyshield/agent/data/AgentSettings.kt").substringAfter("suspend fun clearPairing()")
        assertTrue(unpair.indexOf("SosCountdown.unpaired(context)") in 0 until unpair.indexOf("SECURE_DEVICE_TOKEN, null"))
    }

    @Test
    fun `the countdown notice mentions no SOS and stays off the locked screen`() {
        val notice = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosCountdownNotice.kt")
        assertTrue(notice.contains("VISIBILITY_SECRET"))
        assertTrue(notice.contains("setSound(null, null)"))
        assertTrue("Cancel only on the unlocked phone",
            notice.contains("setAuthenticationRequired(true)") && notice.contains("isKeyguardLocked != false) return"))
        for (dir in listOf("values", "values-ar", "values-fr", "values-tr", "values-ur", "values-in", "values-ms")) {
            val words = Regex("name=\"sos_countdown_notice\">(.*?)<").find(sourceFile("app/src/main/res/$dir/strings.xml"))
            assertTrue(dir, words != null && !words.groupValues[1].contains("SOS", ignoreCase = true))
        }
    }

    @Test
    fun `a default network callback wakes pending SOS work`() {
        val reconnect = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosReconnect.kt")
        assertTrue(reconnect.contains("registerDefaultNetworkCallback"))
        assertTrue(reconnect.contains("override fun onAvailable(network: Network) = wake(context)"))
        assertTrue(reconnect.contains("SosRetryWorker.enqueueReconnect(context, entry.request)"))
    }

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
