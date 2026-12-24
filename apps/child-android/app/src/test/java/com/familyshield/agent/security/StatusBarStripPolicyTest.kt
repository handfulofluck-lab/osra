package com.familyshield.agent.security

import com.familyshield.agent.ui.theme.ChildUxFlags
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** osra-security#161: one row per condition of Ahmed's ruling. Dropping a condition in the policy fails its row. */
class StatusBarStripPolicyTest {
    private val clear = StatusBarStripState(
        enabled = true, manufacturer = "Xiaomi", lockActive = true, lockResumed = true, keyguardLocked = false,
        sosShowing = false, pinGateShowing = false, alarmRinging = false, callRinging = false, audioModeNormal = true,
    )

    private fun shows(s: StatusBarStripState) = StatusBarStripPolicy.shouldShow(s)

    @Test fun showsOverLockOnAXiaomiWhenNothingForbidsIt() {
        for (maker in listOf("Xiaomi", "Redmi", "POCO")) assertTrue(maker, shows(clear.copy(manufacturer = maker)))
    }

    @Test fun theSwitchIsOffByDefaultAndOffMeansNoStrip() {
        assertFalse(ChildUxFlags.xiaomiStatusBarStripEnabled)
        assertFalse(shows(clear.copy(enabled = false)))
        assertFalse(StatusBarStripPolicy.mayTrack(enabled = false, manufacturer = "Xiaomi"))
    }

    @Test fun otherMakersNeverGetIt() {
        for (maker in listOf("samsung", "Google", "", null)) {
            assertFalse("$maker", shows(clear.copy(manufacturer = maker)))
            assertFalse("$maker", StatusBarStripPolicy.mayTrack(enabled = true, manufacturer = maker))
        }
    }

    @Test fun existsOnlyWhileLockIsOnAndInFront() {
        assertFalse(shows(clear.copy(lockActive = false)))
        assertFalse(shows(clear.copy(lockResumed = false)))
    }

    @Test fun neverOverSos() = vetoed { copy(sosShowing = it) }
    @Test fun neverOverThePinScreen() = vetoed { copy(pinGateShowing = it) }
    @Test fun neverOverRing() = vetoed { copy(alarmRinging = it) }
    @Test fun neverOverAnIncomingCall() = vetoed { copy(callRinging = it) }
    @Test fun neverOverThePhonesOwnLockScreen() = vetoed { copy(keyguardLocked = it) }

    @Test fun neverDuringARunningOrEmergencyCall() {
        assertFalse("in a call", shows(clear.copy(audioModeNormal = false)))
        assertFalse("unreadable", shows(clear.copy(audioModeNormal = null)))
    }

    private fun vetoed(change: StatusBarStripState.(Boolean?) -> StatusBarStripState) {
        assertTrue(shows(clear.change(false)))
        assertFalse("active", shows(clear.change(true)))
        assertFalse("unreadable", shows(clear.change(null)))
    }

    @Test fun coversTheStatusBarHeightAndNothingElse() {
        assertEquals(66, StatusBarStripPolicy.heightPx(66, density = 2.75f, inMultiWindow = false))
        assertEquals("limit", 240, StatusBarStripPolicy.heightPx(240, density = 3f, inMultiWindow = false))
        assertNull("too tall", StatusBarStripPolicy.heightPx(241, density = 3f, inMultiWindow = false))
        assertNull("no status bar", StatusBarStripPolicy.heightPx(0, density = 3f, inMultiWindow = false))
        assertNull("unreadable", StatusBarStripPolicy.heightPx(null, density = 3f, inMultiWindow = false))
        assertNull("no density", StatusBarStripPolicy.heightPx(66, density = 0f, inMultiWindow = false))
        assertNull("split screen", StatusBarStripPolicy.heightPx(66, density = 3f, inMultiWindow = true))
    }

    /** Mutant: adding any way to see, log or keep a touch. */
    @Test fun theStripHasNoTouchHandling() {
        val source = File("src/main/java/com/familyshield/agent/services/StatusBarStrip.kt").readText()
        for (word in listOf("MotionEvent", "TouchListener", "onTouch", "ClickListener", "WATCH_OUTSIDE_TOUCH", "GestureDetector")) {
            assertFalse(word, source.contains(word))
        }
        assertTrue("must not take focus from Lock", source.contains("FLAG_NOT_FOCUSABLE"))
    }
}
