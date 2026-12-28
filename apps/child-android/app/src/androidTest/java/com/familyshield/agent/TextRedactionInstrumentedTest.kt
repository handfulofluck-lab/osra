package com.familyshield.agent

import androidx.test.ext.junit.runners.AndroidJUnit4
import com.familyshield.agent.social.TextRedaction
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith

/** Android reads patterns with another engine than the tests on a computer, so the two rows for long texts run here too. */
@RunWith(AndroidJUnit4::class)
class TextRedactionInstrumentedTest {
    /** Mutant: the pattern without its beginning. */
    @Test(timeout = 20_000)
    fun aVeryLongMessageIsHiddenInAMoment() {
        for (part in listOf("a", "5x", "a.", "a@", "a@b", "@a.")) {
            val long = part.repeat(40_000 / part.length)
            TextRedaction.redact(long)
            assertEquals(part, "[email] ", TextRedaction.redact("a@b.co " + long).take(8))
        }
    }

    /** Mutant: no `\G`, so the second address stays. */
    @Test
    fun twoAddressesWithoutASpaceAreBothHidden() {
        assertEquals("[email][email]", TextRedaction.redact("a@b.co1x@c.com"))
        assertEquals("[email][email]", TextRedaction.redact("a@b.co_x@c.com"))
        assertEquals("[email], [email]", TextRedaction.redact("a@b.co, x@c.com"))
    }
}
