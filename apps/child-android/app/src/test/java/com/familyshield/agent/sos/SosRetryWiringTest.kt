package com.familyshield.agent.sos

import java.io.File
import org.junit.Assert.assertFalse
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
        .substringAfter("private fun sendSos()", missingDelimiterValue = "")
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
        assertTrue("one AlertDto is built before the attempt loop", sendSos.contains("val alert = AlertDto("))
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

    /** #2030: Ahmed's condition. The worker is the only place that ends an SOS, so it is the only place that tells. */
    @Test
    fun `an SOS that is given up is told to the child, on the screen or in the notice`() {
        val worker = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosRetryWorker.kt")
        val finish = worker.substringAfter("private fun finish(").substringBefore("internal suspend fun enqueueReconnect")
        assertTrue(finish.contains("SosReconnect.finish(key, status)"))
        assertTrue(finish.contains("if (status.notSent && !SosActivity.isShowing(key)) SosNotSentNotice.show(context, status)"))
        val gaveUp = worker.substringAfter("shouldKeepRetrying(now, queued.tappedAtMs)").substringBefore("return Result.success()")
        assertTrue("the reason is read before the record is removed",
            gaveUp.indexOf("SosPendingStore.hadInternet(") in 0 until gaveUp.indexOf("finish("))
        val reconnect = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosReconnect.kt")
        assertFalse("a reconnect does not end an SOS by itself", reconnect.substringAfter("private fun wake(").contains("failed("))
        val app = sourceFile("app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
        assertTrue("opening the app shows it without the notification",
            app.substringAfter("override fun onResume()").take(400).contains("SosNotSentNotice.openIfWaiting(this)"))
        val lock = sourceFile("app/src/main/java/com/familyshield/agent/commands/LockActivity.kt")
        assertTrue("and so does the end of Lock",
            lock.substringAfter("override fun finish()").take(300).contains("SosNotSentNotice.openIfWaiting(this)"))
    }

    @Test
    fun `an answer that the queue counts as a refusal ends the SOS at the first try`() {
        val refusal = deliver.substringAfter("== SosDeliveryPolicy.Outcome.REFUSED) {", "").substringBefore("val retryable = when (err)")
        assertTrue(refusal.contains("delivery.failed()"))
        assertTrue(refusal.contains("SosRetryWorker.refused(applicationContext, alert.dedupeKey)\n                    return"))
    }

    @Test
    fun `a second SOS launch starts a fresh countdown and shows the current delivery status`() {
        val resumed = source.substringAfter("override fun onNewIntent").substringBefore("private fun sendSos")
        assertTrue(resumed.contains("finish()"))
        assertTrue(resumed.contains("progress = SosDeliveryProgress()"))
        assertTrue(resumed.contains("machine.restart(SystemClock.elapsedRealtime())"))
        assertTrue(source.contains("sosWordsFor(delivery, mayHaveInternet, quickTries)"))
        assertTrue("the sending words end after 10 seconds, whatever a try still does",
            source.contains("delay(SosDeliveryPolicy.SENDING_WORDS_MAX_MS)\n                    progress.quickTriesOver()"))
        assertTrue("a new round starts when a network is back", source.contains(
            "LaunchedEffect(delivery.notSent, mayHaveInternet) {\n                    progress.quickTriesStart()",
        ))
        assertTrue("and as soon as the queue takes over",
            deliver.contains("if (!queued) delivery.failed()\n                    delivery.quickTriesOver()"))
        assertTrue(deliver.indexOf("api.postInternalAlert(alert)") < deliver.indexOf("delivery.delivered()"))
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
