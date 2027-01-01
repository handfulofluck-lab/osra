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

    private val deliver = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosDelivery.kt")
        .substringAfter("suspend fun deliver(")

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
        val enqueueAt = deliver.indexOf("var queued = enqueue(alert, sentAtMs, delivery)")
        val loopAt = deliver.indexOf("while (true)")
        assertTrue("the queue is filled before the fast tries", enqueueAt in 0 until loopAt)
        val successBlock = deliver.substringAfter("post(alert)").substringBefore("return")
        assertTrue(
            "a fast-try success cancels this tap's queue",
            successBlock.contains("finish(alert, true)"),
        )
        assertTrue(
            "an unconfirmed first enqueue is tried again before the activity lets go",
            deliver.contains("if (!queued) queued = enqueue(alert, sentAtMs, delivery)"),
        )
    }

    @Test
    fun `the page hands the real queue, the real server call and the shared pairing question to the delivery`() {
        assertTrue(source.contains("pairing = { SosPairingPolicy.step(settings, it.deviceId, it.childId) }"))
        assertTrue(source.contains("post = { api.postInternalAlert(it.waitedSince(tap, applicationContext)) }"))
        assertTrue(source.contains("SosRetryWorker.enqueue(applicationContext, alert, tappedAtMs, delivery, tap)"))
        assertTrue(source.contains("finish = { alert, delivered -> SosRetryWorker.finish(applicationContext, alert.dedupeKey, delivered) }"))
        val worker = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosRetryWorker.kt")
        assertTrue(worker.contains("SosPairingPolicy.step(entry.agentSettings(), queued.alert.deviceId, queued.alert.childId)"))
        val onHold = worker.substringAfter("if (step != SosPairingStep.SEND) {").substringBefore("} else {")
        assertTrue("the queue keeps the SOS and asks again later", onHold.trim() == "SosDeliveryPolicy.Outcome.RETRY")
    }

    @Test
    fun `try again is there before anything can fail`() {
        val before = sendSos.substringBefore("private suspend fun send(")
        val retryAt = before.indexOf("retry = { if (delivery.retry()) scope.launch { send(sentAtMs, tap, delivery) } }")
        assertTrue(retryAt in 0 until before.indexOf("scope.launch { send(sentAtMs, tap, delivery) }\n        requestFreshFix()"))
    }

    @Test
    fun `the worker keeps one identity and chains its own capped gaps (#1507)`() {
        val worker = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosRetryWorker.kt")
        assertTrue("posts the decoded alert, with how long it waited",
            worker.contains("api.postInternalAlert(queued.alert.waitedSince(queued.tap, applicationContext))"))
        assertTrue("the gap comes from the policy", worker.contains("SosDeliveryPolicy.persistentDelayMs("))
        assertTrue("one age for the day-long cap and the pace of the retries",
            worker.contains("val ageMs = queued.ageMs(applicationContext)") &&
                worker.contains("SosDeliveryPolicy.shouldKeepRetrying(ageMs)") &&
                worker.contains("sinceTapMs = ageMs,"))
        assertFalse("the worker never works out an age from the date itself", worker.contains("currentTimeMillis"))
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
    fun `a second SOS launch never auto-starts a countdown and follows SosReopenPolicy`() {
        val resumed = source.substringAfter("override fun onNewIntent").substringBefore("private fun sendSos")
        assertTrue("EXTRA_DISMISS still closes the SOS screen", resumed.contains("finish()"))
        assertTrue("onNewIntent consults SosReopenPolicy.decide", resumed.contains("SosReopenPolicy.decide("))
        assertTrue("onNewIntent resets on RESET_TO_READY", resumed.contains("SosReopenPolicy.Action.RESET_TO_READY"))
        assertTrue("onNewIntent restarts a fresh countdown on RESTART_COUNTDOWN so a started countdown is never lost", resumed.contains("SosReopenPolicy.Action.RESTART_COUNTDOWN"))
        assertFalse("onNewIntent must never auto-start a countdown via machine.restart", resumed.contains("machine.restart("))
        assertTrue("resetToReady resets the state machine to Idle", source.contains("machine.reset()"))
        assertTrue(source.contains("sosWordsFor(delivery)"))
        assertTrue(deliver.indexOf("post(alert)") < deliver.indexOf("delivery.delivered()"))
        val progressSrc = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosDeliveryProgress.kt")
        assertTrue("delivery timestamp uses the running clock", progressSrc.contains("SystemClock.elapsedRealtime()"))
        assertFalse("delivery timestamp never uses wall clock", progressSrc.contains("currentTimeMillis"))

        val entryFiles = listOf(
            "app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt",
            "app/src/main/java/com/familyshield/agent/commands/LockActivity.kt",
            "app/src/main/java/com/familyshield/agent/enforcement/BlockActivity.kt",
            "app/src/main/java/com/familyshield/agent/location/LocationOffBlockActivity.kt",
            "app/src/main/java/com/familyshield/agent/sos/SosTileService.kt",
        )
        for (rel in entryFiles) {
            val entrySrc = sourceFile(rel)
            assertTrue("$rel must launch SosActivity", entrySrc.contains("SosActivity::class.java"))
            assertFalse("$rel must never pass EXTRA_DISMISS", entrySrc.contains("EXTRA_DISMISS"))
        }
    }

    @Test
    fun `a default network callback wakes pending SOS work`() {
        val reconnect = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosReconnect.kt")
        assertTrue(reconnect.contains("registerDefaultNetworkCallback"))
        assertTrue(reconnect.contains("override fun onAvailable(network: Network) = wake(context)"))
        assertTrue(reconnect.contains("wake(ageMs = { it.ageMs(context) }) { SosRetryWorker.enqueueReconnect(context, it) }"))
        assertFalse("the same age as the worker, not the date", reconnect.contains("currentTimeMillis"))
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
