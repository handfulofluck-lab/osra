package com.familyshield.agent.setup

import android.app.Application
import com.familyshield.agent.security.TamperAlertWorker
import com.familyshield.agent.setup.OnboardingPolicy.Grant
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.io.File

/**
 * #2100: a parent who picks "Approximate" in Android's location question is told what that means, and can go on.
 *
 * Mutants:
 * - `withChoice` returns the rows unchanged -> `approximate location keeps the step open until somebody chooses` fails.
 * - `withChoice` ignores `kept` -> `the kept choice lets the setup go on` fails.
 * - `withChoice` sets `granted = true` when kept -> `a missing Allow all the time stays open` fails.
 * - `watch` tells without `KEY_EXACT_SEEN` -> `a family that chose approximate during the setup is not told` fails.
 * - `watch` ignores `KEY_PARENT_TOLD` -> `the parent is told once each time it is switched off` fails.
 * - `watch` takes `nowMs` instead of the stored time -> `a stop before the mark repeats the same time` fails.
 * - `isKept` ignores `isSwitchedOff` -> `the step stays open until the exact location is back` fails.
 * - `needsAppInfoPage` drops one of its five conditions -> the row that names it fails.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class ApproximateLocationTest {

    private fun rows(missing: Grant? = null) = OnboardingPolicy.rows { it != missing }

    @Test
    fun `approximate location keeps the step open until somebody chooses`() {
        val asked = ApproximateLocation.withChoice(rows(), onlyApproximate = true, kept = false)
        assertEquals(listOf(Grant.LOCATION), OnboardingPolicy.missingRequired(asked))
    }

    @Test
    fun `the kept choice lets the setup go on`() {
        val kept = ApproximateLocation.withChoice(rows(), onlyApproximate = true, kept = true)
        assertTrue(OnboardingPolicy.canComplete(kept))
    }

    @Test
    fun `the exact location is never asked about`() {
        assertFalse(ApproximateLocation.isOnlyApproximate(hasFine = true, hasCoarse = true))
        assertFalse(ApproximateLocation.isOnlyApproximate(hasFine = false, hasCoarse = false))
        assertTrue(ApproximateLocation.isOnlyApproximate(hasFine = false, hasCoarse = true))
        assertEquals(rows(), ApproximateLocation.withChoice(rows(), onlyApproximate = false, kept = false))
    }

    @Test
    fun `a missing Allow all the time stays open`() {
        val kept = ApproximateLocation.withChoice(rows(missing = Grant.LOCATION), onlyApproximate = true, kept = true)
        assertEquals(listOf(Grant.LOCATION), OnboardingPolicy.missingRequired(kept))
    }

    @Test
    fun `the choice is remembered and goes with the pairing`() {
        val app = RuntimeEnvironment.getApplication()
        assertFalse(ApproximateLocation.isKept(app))
        ApproximateLocation.keep(app)
        assertTrue(ApproximateLocation.isKept(app))
        ApproximateLocation.clear(app)
        assertFalse(ApproximateLocation.isKept(app))
    }

    private val app get() = RuntimeEnvironment.getApplication()

    private val told = mutableListOf<Long>()

    private fun exact(at: Long) = ApproximateLocation.watch(app, hasFine = true, hasCoarse = true, nowMs = at) { told += it }

    private fun approximate(at: Long) =
        ApproximateLocation.watch(app, hasFine = false, hasCoarse = true, nowMs = at) { told += it }

    @Test
    fun `the parent is told once each time it is switched off`() {
        exact(1); approximate(2); approximate(3)
        assertEquals(listOf(2L), told)
        exact(4); approximate(5); approximate(6)
        assertEquals(listOf(2L, 5L), told)
    }

    @Test
    fun `a family that chose approximate during the setup is not told`() {
        ApproximateLocation.keep(app)
        approximate(1); approximate(2)
        assertEquals(emptyList<Long>(), told)
        assertTrue(ApproximateLocation.isKept(app))
        assertFalse(ApproximateLocation.isSwitchedOff(app))
    }

    @Test
    fun `no location at all is another alert`() {
        exact(1)
        ApproximateLocation.watch(app, hasFine = false, hasCoarse = false, nowMs = 2) { told += it }
        assertEquals(emptyList<Long>(), told)
        approximate(3)
        assertEquals("switched back on, but only approximate", listOf(3L), told)
    }

    @Test
    fun `a stop before the mark repeats the same time`() {
        exact(1)
        assertThrows(IllegalStateException::class.java) {
            ApproximateLocation.watch(app, hasFine = false, hasCoarse = true, nowMs = 2) { error("stopped") }
        }
        approximate(9)
        assertEquals(listOf(2L), told)
    }

    @Test
    fun `the step stays open until the exact location is back`() {
        ApproximateLocation.keep(app)
        exact(1)
        assertFalse("the exact location ends the old choice", ApproximateLocation.isKept(app))
        approximate(2)
        ApproximateLocation.keep(app)
        assertFalse(ApproximateLocation.isKept(app))
        assertTrue(ApproximateLocation.isSwitchedOff(app))
        exact(3)
        assertFalse(ApproximateLocation.isSwitchedOff(app))
    }

    @Test
    fun `a new pairing starts without the old observation`() {
        exact(1)
        ApproximateLocation.clear(app)
        approximate(2)
        assertEquals(emptyList<Long>(), told)
    }

    /** Mutant: leave the type out of `dedupeKeyFor`, `uniqueWorkName` or `workNameInstant`. */
    @Test
    fun `the alert has its own words, key and work`() {
        val type = TamperAlertWorker.TYPE_PRECISE_LOCATION_OFF
        assertEquals("precise_location_off", type)
        assertEquals("critical", TamperAlertWorker.severityFor(type))
        assertEquals("dev-1|precise_location_off|7", TamperAlertWorker.dedupeKeyFor(type, "dev-1", null, "", "", 7L, 0L))
        assertEquals(
            "tamper_alert_precise_location_off_7",
            TamperAlertWorker.uniqueWorkName(type, TamperAlertWorker.workNameInstant(type, 7L, 0L)),
        )
        assertTrue(TamperAlertWorker.bodyFor(type, "", null).contains("rough location"))
    }

    /** Mutant: drop one of the two calls, or offer "Keep approximate location" after the switch. */
    @Test
    fun `both regular checks look, and the step has no way around`() {
        fun source(path: String) = File("src/main/java/com/familyshield/agent/$path").readText()
        val checks = source("services/ForegroundCommandHost.kt").substringAfter("private suspend fun tamperChecksOnceLocked()").substringBefore("private suspend fun checkWorkerStallWatchdog")
        assertTrue(checks.contains("ApproximateLocation.check(context, settings)"))
        assertTrue(source("telemetry/TelemetryWorker.kt").contains("ApproximateLocation.check("))
        assertTrue(source("setup/PairingActivity.kt").contains("onSkip = if (precise && !ApproximateLocation.isSwitchedOff("))
    }

    @Test
    fun `Settings opens only when Android showed no question`() {
        fun page(was: Boolean = true, fine: Boolean = false, before: Boolean = false, after: Boolean = false, ms: Long = 200) =
            ApproximateLocation.needsAppInfoPage(was, fine, before, after, ms)
        assertTrue("Android answered no by itself", page())
        assertFalse("the first location question", page(was = false))
        assertFalse("the exact location was allowed", page(fine = true))
        assertFalse("the second refusal: the question was on the screen", page(before = true))
        assertFalse("the first refusal: the question was on the screen", page(after = true))
        assertFalse("somebody went back without an answer", page(ms = 1_000))
    }
}
