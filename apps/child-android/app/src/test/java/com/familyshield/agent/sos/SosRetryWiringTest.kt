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
        .substringAfter("private fun sendSos()", missingDelimiterValue = "")
        .substringBefore("private suspend fun lastKnownFix()", missingDelimiterValue = "")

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
        assertTrue(sendSos.contains("SosDeliveryPolicy.isRetryableStatus(err.code())"))
        assertTrue(sendSos.contains("SosDeliveryPolicy.retryDelayMs(attempt)"))
        assertTrue(sendSos.contains("SosDeliveryPolicy.MAX_ATTEMPTS"))
        assertTrue(
            "an IOException is retried and any other exception is terminal",
            sendSos.contains("is java.io.IOException -> true") && sendSos.contains("else -> false"),
        )
        assertTrue("the loop exists rather than one fire-and-forget post", sendSos.contains("while (true)"))
    }

    @Test
    fun `sendSos persists the SOS before the first try and stops the queue on success (#1507)`() {
        val enqueueAt = sendSos.indexOf("var queued = SosRetryWorker.enqueue(applicationContext, alert, sentAtMs)")
        val loopAt = sendSos.indexOf("while (true)")
        assertTrue("the queue is filled before the fast tries", enqueueAt in 0 until loopAt)
        val successBlock = sendSos.substringAfter("api.postInternalAlert(alert)").substringBefore("return@launch")
        assertTrue(
            "a fast-try success cancels this tap's queue",
            successBlock.contains("SosRetryWorker.cancel(applicationContext, alert.dedupeKey)"),
        )
        assertTrue(
            "an unconfirmed first enqueue is tried again before the activity lets go",
            sendSos.contains("if (!queued) queued = SosRetryWorker.enqueue(applicationContext, alert, sentAtMs)"),
        )
    }

    @Test
    fun `the worker keeps one identity, needs a network, and chains its own capped gaps (#1507)`() {
        val worker = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosRetryWorker.kt")
        assertTrue("posts the decoded alert unchanged", worker.contains("api.postInternalAlert(queued.alert)"))
        assertTrue("the gap comes from the policy", worker.contains("SosDeliveryPolicy.persistentDelayMs("))
        assertTrue("the day-long cap is checked", worker.contains("SosDeliveryPolicy.shouldKeepRetrying(now, queued.tappedAtMs)"))
        assertTrue("waits for a network", worker.contains("setRequiredNetworkType(NetworkType.CONNECTED)"))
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

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
