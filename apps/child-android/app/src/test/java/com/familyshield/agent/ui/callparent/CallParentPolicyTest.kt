package com.familyshield.agent.ui.callparent

import com.familyshield.agent.network.dto.ParentCallContactDto
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class CallParentPolicyTest {

    private val mom = ParentCallContactDto(displayName = "Mom", phoneE164 = "+15550100001")
    private val dad = ParentCallContactDto(displayName = "Dad", phoneE164 = "+15550100002")

    @Test
    fun `zero contacts chooses NoNumber instead of an empty dialer`() {
        // #1440: tapping Call a parent in a new family must explain no parent phone number is set
        // rather than launching ACTION_DIAL with no number.
        val decision = CallParentPolicy.decide(emptyList())

        assertEquals(CallParentDecision.NoNumber, decision)
    }

    @Test
    fun `contacts with blank phone numbers are ignored and fall back to NoNumber`() {
        val blank = ParentCallContactDto(displayName = "Mom", phoneE164 = "   ")

        assertEquals(CallParentDecision.NoNumber, CallParentPolicy.decide(listOf(blank)))
        assertEquals(CallParentDecision.Dial(dad.phoneE164), CallParentPolicy.decide(listOf(blank, dad)))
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

    @Test
    fun `all three Call-a-parent screens handle NoNumber with CallParentNoNumberDialog`() {
        val mainJava = locateMainJava()
        val screens = listOf(
            "com/familyshield/agent/commands/LockActivity.kt",
            "com/familyshield/agent/enforcement/BlockActivity.kt",
            "com/familyshield/agent/setup/PairingActivity.kt",
        )
        for (rel in screens) {
            val text = File(mainJava, rel).readText()
            assertTrue("$rel must handle CallParentDecision.NoNumber", text.contains("CallParentDecision.NoNumber"))
            assertTrue("$rel must render CallParentNoNumberDialog", text.contains("CallParentNoNumberDialog("))
        }
    }

    private fun locateMainJava(): File {
        val candidates = listOf(
            File("src/main/java"),
            File("app/src/main/java"),
            File("apps/child-android/app/src/main/java"),
        )
        return candidates.firstOrNull { it.isDirectory }
            ?: error("Could not locate src/main/java from ${File(".").absolutePath}")
    }
}
