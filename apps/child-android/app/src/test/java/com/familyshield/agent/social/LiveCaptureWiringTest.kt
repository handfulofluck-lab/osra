package com.familyshield.agent.social

import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mutants: dropping the live provider leaves a stale event source; dropping the foreground lets an IME mask the active app. */
class LiveCaptureWiringTest {
    @Test
    fun `service supplies resolved foreground and rootInActiveWindow to social capture`() {
        val source = File("src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt").readText()

        assertTrue(source.contains("social.onAccessibilityEvent(event, { rootInActiveWindow }, foregroundPackage = foreground)"))
    }
}
