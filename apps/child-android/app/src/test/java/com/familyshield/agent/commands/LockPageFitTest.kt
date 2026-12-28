package com.familyshield.agent.commands

import com.familyshield.agent.commands.LockPageFit.Fit
import com.familyshield.agent.commands.LockPageFit.Smallest
import org.junit.Assert.assertEquals
import org.junit.Test

class LockPageFitTest {
    /** Logo 80, badge 60, name, headline and two lines 100, everything below 200; the usual spaces take 50 more. */
    private fun fit(room: Int) = LockPageFit.choose(room, extraSpaces = 50, fade = 20) { logo, badge ->
        val top = 100 + (if (logo) 80 else 0) + if (badge) 60 else 0
        Smallest(whole = top + 200, reason = top)
    }

    @Test fun `spaces shrink first, only as far as needed`() {
        assertEquals(Fit(1f, logo = true, badge = true), fit(600))
        assertEquals(Fit(1f, logo = true, badge = true), fit(490))
        assertEquals(Fit(0.5f, logo = true, badge = true), fit(465))
        assertEquals(Fit(0f, logo = true, badge = true), fit(440))
    }

    @Test fun `the pictures stay while the first two lines are clear of the fade, then the logo goes, then the badge`() {
        assertEquals(Fit(0f, logo = true, badge = true), fit(260))
        assertEquals(Fit(0f, logo = false, badge = true), fit(259))
        assertEquals(Fit(0f, logo = false, badge = true), fit(180))
        assertEquals(Fit(0f, logo = false, badge = false), fit(179))
        assertEquals(Fit(0f, logo = false, badge = false), fit(50))
    }
}
