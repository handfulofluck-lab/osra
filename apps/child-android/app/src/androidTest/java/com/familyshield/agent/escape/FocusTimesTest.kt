package com.familyshield.agent.escape

import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith

/** Fixed log lines for the row that times how long a blocked app has the focus. */
@RunWith(AndroidJUnit4::class)
class FocusTimesTest {
    private val app = "com.example.other/"

    private fun line(at: Long, what: String, window: String = "com.example.other/.Main") =
        at to "I input_focus: [$what 1a2b3c $window (server),reason=test]"

    private fun pause(at: Long) = at to "I wm_pause_activity: [0,1,com.example.other/.Main,userLeaving=true]"

    @Test
    fun focusAfterThePauseCountsUntilItIsLost() {
        assertEquals(300L, FocusTimes.focusedMs(listOf(pause(100), line(150, "Focus entering"), line(450, "Focus leaving")), app))
        // The row's limit is 1,000 ms, so this one is red.
        assertEquals(1_200L, FocusTimes.focusedMs(listOf(pause(100), line(150, "Focus entering"), line(1_350, "Focus leaving")), app))
    }

    @Test
    fun focusWithoutAnEndIsUnknown() {
        assertNull(FocusTimes.focusedMs(listOf(line(150, "Focus entering"), pause(400)), app))
        assertNull(
            FocusTimes.focusedMs(listOf(line(1, "Focus entering"), line(9, "Focus leaving"), line(20, "Focus entering")), app),
        )
    }

    @Test
    fun anotherWindowEndsItAndEveryStretchCounts() {
        val lines = listOf(
            line(0, "Focus entering"),
            line(200, "Focus entering", "com.example.home/.Home"),
            line(500, "Focus entering"),
            line(700, "Focus leaving"),
        )
        assertEquals(400L, FocusTimes.focusedMs(lines, app))
        assertEquals(0L, FocusTimes.focusedMs(listOf(line(5, "Focus entering", "com.example.home/.Home")), app))
    }
}
