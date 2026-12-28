package com.familyshield.agent.security

import androidx.work.Data
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** A waiting alert stays with the pairing it belongs to: a copy of its input carries every value. */
class TamperAlertInputTest {

    /** Every value differs from what an empty job would answer, so a value that is lost shows. */
    private val first = TamperAlertWorker.inputOf(
        type = TamperAlertWorker.TYPE_GUARD_TRIGGERED,
        detail = "detail",
        eventAtMs = 1_000L,
        windowStartMs = 2_000L,
        attemptCount = 3,
        screens = listOf("ADMIN", "APP_INFO"),
        app = "com.example.app",
        layout = "split",
        accessibilityState = "off",
        recoveryRoute = "route",
        recheckBeforeSend = true,
        originDeviceId = "device-1",
    )

    private val changedOnPurpose = mapOf<String, Any?>("recheck_before_send" to false, "tls_slow_mode" to true)

    private fun assertOnlyThePurposeDiffers(before: Data, after: Data) {
        val expected = before.keyValueMap + changedOnPurpose
        assertEquals(expected, after.keyValueMap)
    }

    @Test
    fun `the first job in this test leaves no value empty`() {
        val empty = first.keyValueMap.filterValues { it == null || it == "" || it == 0 || it == 0L || it == false }
        assertEquals(emptyMap<String, Any?>(), empty)
        assertEquals("device-1", first.getString("origin_device_id"))
    }

    @Test
    fun `a copy has every value, apart from the two changed on purpose`() {
        assertOnlyThePurposeDiffers(first, TamperAlertWorker.copyOfInput(first))
    }

    @Test
    fun `a copy of a copy still has them all`() {
        val second = TamperAlertWorker.copyOfInput(first)
        assertEquals(second.keyValueMap, TamperAlertWorker.copyOfInput(second).keyValueMap)
    }

    @Test
    fun `a value nobody has thought of yet is taken along too`() {
        val withMore = Data.Builder().putAll(first).putString("a_new_value", "kept").build()
        assertOnlyThePurposeDiffers(withMore, TamperAlertWorker.copyOfInput(withMore))
    }

    /** The two functions above are the ones the worker really uses. */
    @Test
    fun `both jobs are built by these functions`() {
        val source = listOf(File("src/main/java"), File("app/src/main/java")).first(File::exists)
            .resolve("com/familyshield/agent/security/TamperAlertWorker.kt").readText()
        val later = source.substringAfter("private fun reenqueueWithSlowTlsBackoff").substringBefore("private fun guardWindow")
        assertTrue(later.contains(".setInputData(copyOfInput(inputData))"))
        val start = source.substringAfter("        fun enqueue(").substringBefore("private const val DIRECT_ALERT_TIMEOUT_MS")
        assertTrue(Regex("""\.setInputData\(\s*inputOf\(""").containsMatchIn(start))
        assertEquals("only these two start such a job", 2, Regex("""\.setInputData\(""").findAll(source).count())
    }
}
