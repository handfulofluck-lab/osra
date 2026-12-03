package com.familyshield.agent.social

import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mutant: dropping the live provider from the service call leaves trailing reads on a stale event source. */
class LiveCaptureWiringTest {
    @Test
    fun `service supplies rootInActiveWindow to social capture`() {
        val source = File("src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()

        assertTrue(source.contains("social.onAccessibilityEvent(event, { rootInActiveWindow })"))
    }
}
