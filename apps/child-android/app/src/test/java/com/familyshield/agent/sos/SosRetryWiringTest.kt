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
