package com.familyshield.agent.receivers

import com.familyshield.agent.BuildConfig
import org.junit.Assert.assertEquals
import org.junit.Test

/** #1799: the "updated" alert tells the parent which build is installed now. */
class ReplacedAlertTest {
    @Test
    fun `carries the installed build as text and stays informational`() {
        val alert = replacedAlert("child-1", "dev-1", lastUpdateMs = 1_000L, build = 1800)
        assertEquals(mapOf("type" to "replaced", "build" to "1800"), alert.metadata)
        assertEquals("info", alert.severity)
        assertEquals("tamper", alert.category)
    }

    @Test
    fun `names this app's own build by default`() {
        val alert = replacedAlert("child-1", "dev-1", lastUpdateMs = 1_000L)
        assertEquals(BuildConfig.VERSION_CODE.toString(), alert.metadata["build"])
    }
}
