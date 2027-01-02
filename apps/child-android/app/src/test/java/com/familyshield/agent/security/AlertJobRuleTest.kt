package com.familyshield.agent.security

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Alert jobs use the same rule as SOS jobs on older Android versions. */
class AlertJobRuleTest {

    @Test
    fun `an alert job is expedited from Android 12 on and never with a delay`() {
        for (sdk in 26..36) {
            assertEquals("sdk $sdk", sdk >= 31, AccessibilityRecoveryPolicy.shouldUseExpeditedWork(0L, sdk))
            assertEquals("sdk $sdk, delayed", false, AccessibilityRecoveryPolicy.shouldUseExpeditedWork(10L, sdk))
        }
    }

    /** Also for a worker that is added later. */
    @Test
    fun `an expedited worker has its notification or asks for the Android version first`() {
        val expedited = main().walkTopDown().filter { it.extension == "kt" && CALL.containsMatchIn(it.readText()) }.toList()
        assertTrue("the workers are found: ${expedited.map { it.name }}", expedited.size >= 4)
        for (file in expedited) {
            val source = file.readText()
            if ("override suspend fun getForegroundInfo()" in source) continue
            for (call in CALL.findAll(source)) {
                val before = source.substring(0, call.range.first).trimEnd().lines().last().trim()
                assertTrue(
                    "${file.name}: `$before` before setExpedited",
                    before.startsWith("if (") && "Build.VERSION.SDK_INT >= Build.VERSION_CODES.S" in before,
                )
            }
        }
    }

    /** New alert jobs follow the rule, and stored ones have the same notification as other jobs. */
    @Test
    fun `both alert workers follow the rule`() {
        for (name in listOf("TamperAlertWorker", "ProtectionRemovedWorker")) {
            val source = File(main(), "com/familyshield/agent/security/$name.kt").readText()
            assertTrue(name, "CommandPollWorker.jobNotice(applicationContext)" in source)
            for (call in CALL.findAll(source)) {
                val before = source.substring(0, call.range.first).trimEnd().lines().last().trim()
                assertTrue("$name: `$before`", before.startsWith("if (AccessibilityRecoveryPolicy.shouldUseExpeditedWork("))
            }
        }
    }

    /** The round itself is not started in a test; the device rows call what it calls. */
    @Test
    fun `the regular round looks for a saved notice and lets a waiting job keep its turn`() {
        val round = File(main(), "com/familyshield/agent/services/ForegroundCommandHost.kt").readText()
            .substringAfter("private suspend fun tamperChecksOnceLocked() {").substringBefore("\n    }")
        assertTrue("the round: $round", "ProtectionRemovedWorker.enqueueIfSaved(context)" in round)
        val again = File(main(), "com/familyshield/agent/security/ProtectionRemovedWorker.kt").readText()
            .substringAfter("fun enqueueIfSaved(").substringBefore("\n        }")
        assertTrue("KEEP: $again", "ExistingWorkPolicy.KEEP" in again && "REPLACE" !in again)
        assertTrue("the saved notice stays as it is: $again", "setPending" !in again)
    }

    private fun main(): File = listOf("src/main/java", "app/src/main/java").map(::File).first { it.isDirectory }

    private companion object {
        /** The call itself, also in a chain, and not a word in a comment. */
        val CALL = Regex("""(?m)^\s*(?:\w+)?\.?setExpedited\(""")
    }
}
