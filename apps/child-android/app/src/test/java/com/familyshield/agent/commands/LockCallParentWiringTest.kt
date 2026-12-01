package com.familyshield.agent.commands

import java.io.File
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1394 review (Claude, 7319905824): only the lock screen's "Call a parent" button moves onto
 * `CallParentPolicy`/`CallParentChooser`, as BlockActivity already is. The emergency control stays on its
 * own helper so a policy or chooser failure can never take the emergency call with it.
 *
 * Mutants: routing `onEmergencyCall` through `openCallParent` fails the second row; pointing
 * `onCallParent` back at `::openDialer` fails the first.
 */
class LockCallParentWiringTest {

    private val source = File(
        "src/main/java/com/familyshield/agent/commands/LockActivity.kt",
    ).readText()

    @Test
    fun `the parent button routes through the shared policy and chooser`() {
        assertTrue(source.contains("onCallParent = ::openCallParent"))
        assertTrue(
            source.contains(
                "CallParentPolicy.decide(rules.cachedRules()?.parentCall?.contacts.orEmpty())",
            ),
        )
        assertTrue(source.contains("CallParentChooser("))
        // A chosen contact dials that contact's own number, not the bare dialer.
        assertTrue(source.contains("openParentDialer(contact.phoneE164)"))
    }

    @Test
    fun `the emergency action keeps its own dialer unchanged`() {
        assertTrue(source.contains("onEmergencyCall = ::openEmergencyDialer"))
        val emergency = source
            .substringAfter("private fun openEmergencyDialer()")
            .substringBefore("private fun openCallParent()")
        assertTrue(emergency.contains("LockEmergencyDialPolicy.EMERGENCY_DIALER_ACTION"))
        assertTrue(emergency.contains("LockEmergencyDialPolicy.selectEmergencyRoute(hasHandler)"))
        // The fallback is still the plain helper, and nothing parent-related leaks into this path.
        assertTrue(emergency.contains("openDialer()"))
        assertFalse(emergency.contains("CallParentPolicy"))
        assertFalse(emergency.contains("callParentChoices"))
        assertFalse(emergency.contains("openParentDialer"))
    }
}
