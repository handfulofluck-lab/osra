package com.familyshield.agent.setup

import android.app.Application
import com.familyshield.agent.setup.OnboardingPolicy.Grant
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * #2100: a parent who picks "Approximate" in Android's location question is told what that means, and can go on.
 *
 * Mutants:
 * - `withChoice` returns the rows unchanged -> `approximate location keeps the step open until somebody chooses` fails.
 * - `withChoice` ignores `kept` -> `the kept choice lets the setup go on` fails.
 * - `withChoice` sets `granted = true` when kept -> `a missing Allow all the time stays open` fails.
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
