package com.familyshield.agent.services

import android.app.Application
import android.os.Build
import com.familyshield.agent.enforcement.WindowBounds
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.util.ReflectionHelpers

/** The cover belongs at the place of its window from the first moment on, also after that window has moved. */
@RunWith(RobolectricTestRunner::class)
@Config(application = Application::class, sdk = [34])
class PipCoverMovesAtOnceTest {
    private val place = WindowBounds(10, 20, 700, 800)
    private fun params() = PipCoverOverlay(RuntimeEnvironment.getApplication()).params(place)

    /** Mutant: Android's own slide to the new place. */
    @Test
    fun `the cover jumps to its new place`() {
        assertFalse(params().canPlayMoveAnimation())
    }

    /** Mutant: an older phone is asked for a switch that it doesn't have, which would end in a crash. */
    @Test
    fun `the switch is left alone before Android 14`() {
        val now = Build.VERSION.SDK_INT
        val params = try {
            ReflectionHelpers.setStaticField(Build.VERSION::class.java, "SDK_INT", 33)
            params()
        } finally {
            ReflectionHelpers.setStaticField(Build.VERSION::class.java, "SDK_INT", now)
        }
        assertTrue(params.canPlayMoveAnimation())
        assertEquals(listOf(10, 20, 690, 780), listOf(params.x, params.y, params.width, params.height))
    }
}
