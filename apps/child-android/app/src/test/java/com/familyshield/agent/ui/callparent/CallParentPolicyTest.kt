package com.familyshield.agent.ui.callparent

import com.familyshield.agent.network.dto.ParentCallContactDto
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class CallParentPolicyTest {

    private val mom = ParentCallContactDto(displayName = "Mom", phoneE164 = "+15550100001")
    private val dad = ParentCallContactDto(displayName = "Dad", phoneE164 = "+15550100002")

    @Test
    fun `zero contacts chooses the empty dialer`() {
        // Mutant: requiring a contact for the empty path removes the existing generic dialer behavior.
        val decision = CallParentPolicy.decide(emptyList())

        assertEquals(CallParentDecision.Dial(null), decision)
        assertNull((decision as CallParentDecision.Dial).dialUri)
    }

    @Test
    fun `one contact chooses a raw tel URI without presentation isolates`() {
        // Mutant: choosing for one contact, or dialing presentation(), breaks direct dialing.
        val decision = CallParentPolicy.decide(listOf(mom))

        assertEquals(CallParentDecision.Dial(mom.phoneE164), decision)
        assertEquals("tel:+15550100001", (decision as CallParentDecision.Dial).dialUri)
    }

    @Test
    fun `two contacts choose both and isolate only their presentation`() {
        // Mutant: direct dialing the first contact, dropping LRI/PDI, or mutating raw DTO values.
        val decision = CallParentPolicy.decide(listOf(mom, dad))

        assertEquals(CallParentDecision.Choose(listOf(mom, dad)), decision)
        val choices = (decision as CallParentDecision.Choose).contacts
        assertEquals(listOf(mom, dad), choices)
        assertEquals(
            CallParentContactPresentation(
                displayName = "\u2068Mom\u2069",
                phoneE164 = "\u2066+15550100001\u2069",
            ),
            CallParentPolicy.presentation(choices[0]),
        )
        assertEquals(
            CallParentContactPresentation(
                displayName = "\u2068Dad\u2069",
                phoneE164 = "\u2066+15550100002\u2069",
            ),
            CallParentPolicy.presentation(choices[1]),
        )
    }

    @Test
    fun `selecting the second contact dials that contacts raw number`() {
        // Mutant: always selecting contacts[0] dials Mom when the child taps Dad.
        val decision = CallParentPolicy.decide(listOf(mom, dad)) as CallParentDecision.Choose

        val selected = CallParentPolicy.dial(decision.contacts[1])

        assertEquals(dad.phoneE164, selected.phoneE164)
        assertEquals("tel:+15550100002", selected.dialUri)
    }
}
