package com.familyshield.agent.location

import android.app.Application
import android.location.LocationManager
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * #2030: a child whose phone stands on "Turn Location back on" can call for help, and SOS leads back to that page.
 *
 * Mutants: take the SOS button or its wiring away; put another button above "Emergency call"; paint SOS red; go back
 * to the page when Location is on again, or never.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class LocationOffSosTest {

    private val app: Application = RuntimeEnvironment.getApplication()

    private fun openedAfterSos(blocked: Boolean, locationOn: Boolean): String? {
        if (blocked) LocationOffState.markTurnedOff(app, 1_000L) else LocationOffState.clear(app)
        shadowOf(app.getSystemService(LocationManager::class.java)).setLocationEnabled(locationOn)
        LocationOffController.returnToBlockScreenAfterSos(app)
        return shadowOf(app).nextStartedActivity?.component?.className
    }

    @Test
    fun `after SOS the page comes back while Location is off`() {
        assertEquals(LocationOffBlockActivity::class.java.name, openedAfterSos(blocked = true, locationOn = false))
    }

    @Test
    fun `after SOS nothing opens when Location is on again or the phone was not blocked`() {
        assertNull(openedAfterSos(blocked = true, locationOn = true))
        assertNull(openedAfterSos(blocked = false, locationOn = false))
    }

    @Test
    fun `SOS stands with the other help, Emergency call first, and is not red`() {
        val page = source("location/LocationOffBlockActivity.kt")
        assertTrue(page.contains("onSendSos = ::openSos"))
        val order = listOf(
            "R.string.location_off_open_settings",
            "HelpButton(R.string.lock_emergency_call, onEmergencyCall)",
            "HelpButton(R.string.c02_call_parent, onCallParent)",
            "HelpButton(R.string.c02_send_sos_row, onSendSos)",
        ).map(page::indexOf)
        assertTrue("$order", order.first() > 0)
        assertEquals(order.sorted(), order)
        assertFalse(page.contains(".danger"))
    }

    @Test
    fun `closing SOS goes through the way back`() {
        assertTrue(source("sos/SosActivity.kt").contains("LocationOffController.returnToBlockScreenAfterSos(this)"))
    }

    private fun source(path: String): String =
        listOf("src/main", "app/src/main").map { File(it, "java/com/familyshield/agent/$path") }.first(File::isFile).readText()
}
