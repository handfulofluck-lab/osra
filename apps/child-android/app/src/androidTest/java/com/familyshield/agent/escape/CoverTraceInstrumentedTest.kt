package com.familyshield.agent.escape

import android.app.Activity
import android.app.Application
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class CoverTraceInstrumentedTest {
    /** Mutants: polling policy on success, omitting false, or masking an assertion on lookup failure. */
    @Test
    fun blockPolicyIsReadOnlyOnFailureAndUnknownIsDistinctFromAllow() {
        val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as Application
        var reads = 0
        for (expected in listOf(true, false, null)) {
            val trace = EscapeTestSupport.CoverTrace(Activity::class.java, stillBlocked = {
                reads++
                expected ?: error("no policy available")
            })
            val before = reads
            trace.observe(app) { Unit }
            assertEquals(before, reads)
            val original = AssertionError("cover absent")
            val failure = runCatching {
                trace.observe<Unit>(app) { throw original }
            }.exceptionOrNull()
            assertSame(original, failure?.cause)
            assertEquals(before + 1, reads)
            assertTrue(failure?.message.orEmpty().contains("stillBlocked=$expected"))
        }
    }

    /** Mutant: swallowing the assertion, retrying the action or dropping its cause must fail this row. */
    @Test
    fun failureRetainsCauseAndNeverReplaysTheTrigger() {
        val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as Application
        val trace = EscapeTestSupport.CoverTrace(Activity::class.java)
        val original = AssertionError("expected control")
        var attempts = 0
        val error = runCatching {
            trace.observe<Unit>(app) {
                attempts++
                trace.triggered(EscapeTestSupport.CoverTrace.Selection.LABEL)
                throw original
            }
        }.exceptionOrNull()
        assertEquals(1, attempts)
        assertTrue(error is AssertionError)
        assertSame(original, error?.cause)
        val message = error?.message.orEmpty()
        assertTrue(message.contains("selection=LABEL"))
        assertTrue(Regex("triggerMs=[0-9]+").containsMatchIn(message))
    }

    /** Mutant: eagerly polling the foreground or letting a failed sample hide the original assertion. */
    @Test
    fun foregroundIsSampledOnlyAfterFailureAndCannotMaskIt() {
        val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as Application
        var samples = 0
        val trace = EscapeTestSupport.CoverTrace(Activity::class.java) {
            samples++
            error("unavailable")
        }
        trace.observe(app) { trace.triggered() }
        assertEquals(0, samples)
        val original = AssertionError("visibility")
        val failure = runCatching {
            trace.observe<Unit>(app) {
                trace.triggered()
                assertEquals(0, samples)
                throw original
            }
        }.exceptionOrNull()
        assertEquals(1, samples)
        assertSame(original, failure?.cause)
        assertTrue(failure?.message.orEmpty().contains("targetForeground=null"))
    }
}
