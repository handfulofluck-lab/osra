package com.familyshield.agent.enforcement

import android.app.Application
import android.content.Context
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.network.dto.ScreenTimeRuleDto
import java.time.ZoneId
import java.time.ZonedDateTime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * #2610 repair (Codex 8253967797 points 2 and 3): #1445 stays the single bedtime-Unlock decision. A handled
 * Unlock whose rules were not cached yet keeps its own two instants (issued by the server, handled on the phone)
 * until the rules are there; then the same rule decides with those instants, never a fresh "now": the same
 * 150 ms delay suppresses tonight's bedtime only when both instants fall inside the same window.
 *
 * Mutants, one per row:
 * - a fresh "now" used instead of the recorded instants -> [an Unlock issued before bedtime ...].
 * - rules missing treated as "no suppression" or as suppression -> [pending unlock with rules missing waits ...].
 * - the pending Unlock forgotten by a newer command or unlink -> [pending unlock is cleared ...].
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class BedtimeUnlockPendingTest {

    private val context: Context get() = RuntimeEnvironment.getApplication()

    private fun rules(start: String = "21:00", end: String = "07:00") = RuleSetDto(
        id = "r-1",
        childId = "c-1",
        screenTime = ScreenTimeRuleDto(bedtimeStart = start, bedtimeEnd = end),
    )

    private fun ms(day: Int, hour: Int, minute: Int, second: Int, nanos: Int): Long =
        ZonedDateTime.of(2026, 12, day, hour, minute, second, nanos, ZoneId.systemDefault()).toInstant().toEpochMilli()

    @Before
    fun clean() {
        BedtimeLockOverrideStore.clear(context)
    }

    @Test
    fun `pending unlock with rules missing waits, then suppresses the same window with its own instants`() {
        val handled = ms(3, 21, 0, 0, 150_000_000) // 21:00:00.150, inside the window
        val issued = handled - 150 // 21:00:00.000, inside too
        BedtimeLockOverrideStore.notePendingUnlock(context, issued, handled)

        // Rules not there yet: nothing is decided, the two instants wait.
        assertTrue("a pending Unlock exists while the rules are missing", BedtimeLockOverrideStore.resolvePendingUnlock(context, null))
        assertEquals(issued to handled, BedtimeLockOverrideStore.pendingUnlock(context))
        assertNull("nothing suppressed yet", BedtimeLockOverrideStore.suppressedWindowId(context))

        // Rules arrive: #1445 decides with the recorded instants and suppresses exactly that window.
        assertTrue(BedtimeLockOverrideStore.resolvePendingUnlock(context, rules()))
        assertEquals("2026-12-03|21:00-07:00", BedtimeLockOverrideStore.suppressedWindowId(context))
        assertNull("the pending Unlock is spent", BedtimeLockOverrideStore.pendingUnlock(context))
        assertFalse("a second resolve finds nothing pending", BedtimeLockOverrideStore.resolvePendingUnlock(context, rules()))
    }

    @Test
    fun `an Unlock issued before bedtime with the same 150 ms delay suppresses nothing`() {
        val handled = ms(3, 21, 0, 0, 50_000_000) // 21:00:00.050, inside the window
        val issued = handled - 150 // 20:59:59.900, before the window
        BedtimeLockOverrideStore.notePendingUnlock(context, issued, handled)

        assertTrue(BedtimeLockOverrideStore.resolvePendingUnlock(context, rules()))
        assertNull("issued before the window: tonight's bedtime is not suppressed", BedtimeLockOverrideStore.suppressedWindowId(context))
        assertNull("evaluated once and spent", BedtimeLockOverrideStore.pendingUnlock(context))
    }

    @Test
    fun `pending unlock is cleared by a newer command or an unlink`() {
        BedtimeLockOverrideStore.notePendingUnlock(context, 1_000L, 2_000L)
        BedtimeLockOverrideStore.clearPendingUnlock(context)
        assertNull(BedtimeLockOverrideStore.pendingUnlock(context))

        BedtimeLockOverrideStore.suppress(context, "2026-12-03|21:00-07:00")
        BedtimeLockOverrideStore.notePendingUnlock(context, 1_000L, 2_000L)
        BedtimeLockOverrideStore.clear(context) // unlink / probe reset
        assertNull(BedtimeLockOverrideStore.pendingUnlock(context))
        assertNull(BedtimeLockOverrideStore.suppressedWindowId(context))
    }
}
