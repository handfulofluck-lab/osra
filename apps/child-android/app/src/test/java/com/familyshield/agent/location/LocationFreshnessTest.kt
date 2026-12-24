package com.familyshield.agent.location

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** #1867: old fixes are not news, a gap makes the phone ask, and a walk counts as moving. Synthetic positions. */
class LocationFreshnessTest {

    private val minute = 60_000L
    private val policy = LocationFreshnessPolicy

    // ---- Which fix is news --------------------------------------------------------------------------

    /** Mutant: `>=` instead of `>` and the same cached fix is queued every 5 minutes. */
    @Test
    fun `the same fix and an older one are not news`() {
        assertTrue(policy.isNewer(null, 1_000L))
        assertFalse(policy.isNewer(1_000L, 1_000L))
        assertFalse(policy.isNewer(1_000L, 999L))
        assertTrue(policy.isNewer(1_000L, 1_001L))
    }

    /** Mutant: read `Location.time` instead and a phone whose clock was set back drops every new fix. */
    @Test
    fun `the since-boot time decides, not the wall clock`() {
        val taken = policy.takenAtMs(fixElapsedNanos = 90_000L * 1_000_000L, fixWallMs = 0L, nowMs = 100_000L, nowWallMs = 999_999_999L)
        assertEquals(90_000L, taken)
    }

    @Test
    fun `without a since-boot time the age comes from the wall clock`() {
        assertEquals(70_000L, policy.takenAtMs(0L, fixWallMs = 1_000_000L, nowMs = 100_000L, nowWallMs = 1_030_000L))
    }

    /** Mutant: drop the cap and one fix "from the future" blocks every later one. */
    @Test
    fun `a fix is never taken later than now`() {
        assertEquals(100_000L, policy.takenAtMs(500_000L * 1_000_000L, 0L, nowMs = 100_000L, nowWallMs = 0L))
        assertEquals(100_000L, policy.takenAtMs(0L, fixWallMs = 9_000_000L, nowMs = 100_000L, nowWallMs = 1_000_000L))
    }

    // ---- When to ask --------------------------------------------------------------------------------

    private fun due(newest: Long? = 0L, started: Long = 0L, lastAsk: Long? = null, failed: Int = 0, now: Long) =
        policy.refreshDue(newest, started, lastAsk, failed, now)

    /** Mutant: `return false` (the old behaviour, nothing asks) and the second line fails. */
    @Test
    fun `asks once the newest fix is older than an interval and a tick`() {
        assertFalse(due(now = 6 * minute - 1))
        assertTrue(due(now = 6 * minute))
    }

    @Test
    fun `with no fix at all the age counts from the start of the service`() {
        assertFalse(due(newest = null, started = 10 * minute, now = 15 * minute))
        assertTrue(due(newest = null, started = 10 * minute, now = 16 * minute))
    }

    /** Mutant: ignore [failed] and a phone in a cellar asks every 5 minutes all day. */
    @Test
    fun `failed requests wait 5, 10, 20 and then 30 minutes`() {
        assertEquals(
            listOf(5L, 5L, 10L, 20L, 30L, 30L, 30L),
            listOf(0, 1, 2, 3, 4, 5, 500).map { policy.retryAfterMs(it) / minute },
        )
        assertFalse(due(lastAsk = 60 * minute, failed = 3, now = 80 * minute - 1))
        assertTrue(due(lastAsk = 60 * minute, failed = 3, now = 80 * minute))
    }

    @Test
    fun `the log names the accuracy in steps only`() {
        assertEquals(
            listOf("unknown", "<=20m", "<=100m", "<=1km", ">1km"),
            listOf(0f, 12.3f, 20.1f, 999f, 1500f).map(policy::accuracyBucket),
        )
    }

    // ---- Moving -------------------------------------------------------------------------------------

    /** A position [metres] north of a made-up start. */
    private fun fix(at: Long, metres: Double, accuracy: Float = 20f, speed: Float? = null) =
        FixPoint(at, metres / 111_194.9, 0.0, accuracy, speed)

    /** Mutant: put 5 m/s back and the walk is "sitting still". */
    @Test
    fun `a walk with a speed counts as moving, a phone at rest does not`() {
        assertTrue(MotionTracker().onFix(fix(0, 0.0, speed = 1.4f)))
        assertTrue(MotionTracker().onFix(fix(0, 0.0, speed = 1.0f)))
        assertFalse(MotionTracker().onFix(fix(0, 0.0, speed = 0.9f)))
        assertFalse(MotionTracker().onFix(fix(0, 0.0)))
    }

    /** Mutant: drop the distance rule and a walker whose fixes carry no speed is located every 5 minutes. */
    @Test
    fun `a walk without a speed is seen at the second stationary fix`() {
        val tracker = MotionTracker()
        assertFalse(tracker.onFix(fix(0, 0.0, accuracy = 60f)))
        assertTrue(tracker.onFix(fix(5 * minute, 420.0, accuracy = 60f)))
    }

    /**
     * Mutant: move the anchor with every fix, or drop the hold, and the 42 m between two fixes never
     * exceeds their accuracy, so the walker falls back to 5 minutes after the first 30 seconds.
     */
    @Test
    fun `the walk goes on at 30 s fixes although each step is smaller than the accuracy`() {
        val tracker = MotionTracker()
        tracker.onFix(fix(0, 0.0, accuracy = 60f))
        for (i in 0..40) {
            val at = 5 * minute + i * 30_000L
            assertTrue("fix $i", tracker.onFix(fix(at, 1.4 * at / 1000, accuracy = 60f)))
        }
    }

    /** Mutant: never end the hold and a child who arrived costs a fix every 30 s for the rest of the day. */
    @Test
    fun `it ends three minutes after the last sign`() {
        val tracker = MotionTracker()
        tracker.onFix(fix(0, 0.0, speed = 1.4f))
        assertTrue(tracker.onFix(fix(3 * minute - 1, 5.0)))
        assertFalse(tracker.onFix(fix(3 * minute, 5.0)))
    }

    /** Mutant: compare with the 50 m only and the jitter of rough fixes keeps a phone on a table "moving". */
    @Test
    fun `jitter inside the accuracy of the fixes is not a walk`() {
        val tracker = MotionTracker()
        listOf(0.0, 90.0, 10.0, 110.0, 0.0).forEachIndexed { i, metres ->
            assertFalse(tracker.onFix(fix(i * 5 * minute, metres, accuracy = 60f)))
        }
        val exact = MotionTracker()
        exact.onFix(fix(0, 0.0, accuracy = 5f))
        assertFalse("50 m is the least that counts", exact.onFix(fix(5 * minute, 45.0, accuracy = 5f)))
    }

    @Test
    fun `reset forgets the place`() {
        val tracker = MotionTracker()
        tracker.onFix(fix(0, 0.0, speed = 2f))
        tracker.reset()
        assertFalse(tracker.moving)
        assertFalse(tracker.onFix(fix(5 * minute, 5_000.0)))
    }
}
