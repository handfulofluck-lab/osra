package com.familyshield.agent.escape

import android.app.Application
import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.setup.BatterySwitchPolicy
import com.familyshield.agent.setup.BatterySwitchRoute
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * ADR-0098 on a real Android: the app can see the phone's battery screens, and the one it opens stays open. Without the
 * `<queries>` lines Android hides them, every phone would count as one without the switch, and the required step would be
 * skipped. Mutants: take the two lines out of the manifest; open the one-tap question on the Play build.
 */
@RunWith(AndroidJUnit4::class)
class BatterySwitchInstrumentedTest {

    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app = instrumentation.targetContext.applicationContext as Application
    private lateinit var device: UiDevice

    @Before
    fun setUp() {
        device = EscapeTestSupport.configureUiDevice(instrumentation)
    }

    @After
    fun tearDown() {
        device.pressHome()
        device.waitForIdle()
    }

    @Test
    fun thePhoneHasABatteryScreenAndItStaysOpen() {
        val oneTap = BatterySwitchPolicy.mayAskOneTap(app)
        val route = BatterySwitchPolicy.routeFor(app, activeDeviceAdmin = false)
        assertEquals(if (oneTap) BatterySwitchRoute.ONE_TAP else BatterySwitchRoute.LIST, route)

        val screen = if (oneTap) BatterySwitchPolicy.oneTapIntent(app) else BatterySwitchPolicy.listIntent()
        app.startActivity(screen.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))
        val settings = By.pkg(SETTINGS)
        assertTrue(
            "the battery screen opens (focus: ${EscapeTestSupport.focusSummary(instrumentation)})",
            device.wait(Until.hasObject(settings), EscapeTestSupport.DEFAULT_TIMEOUT_MS),
        )
        // A refused question closes by itself within moments.
        assertEquals("the battery screen stays open", null, device.wait(Until.gone(settings), STAYS_MS).takeIf { it })
    }

    private companion object {
        const val SETTINGS = "com.android.settings"
        const val STAYS_MS = 3_000L
    }
}
