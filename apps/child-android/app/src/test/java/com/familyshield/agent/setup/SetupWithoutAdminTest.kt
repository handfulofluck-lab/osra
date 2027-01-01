package com.familyshield.agent.setup

import android.app.Application
import android.content.Context
import android.provider.Settings
import com.familyshield.agent.setup.OnboardingPolicy.Grant
import com.familyshield.agent.setup.SetupWithoutAdmin.State
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import java.io.File

/**
 * A Samsung phone with an old device admin entry can finish the setup without device admin, and nothing else is left out.
 *
 * Mutants:
 * - `withChoice` returns the rows unchanged -> `the setup finishes and blocking starts` fails.
 * - `withChoice` touches every row -> `any second missing permission keeps the setup open` fails.
 * - `mayChoose` ignores `refusedAtBoot`, `adminWasOn` or `setupCompleted` -> the test that names it fails.
 * - `holdsNow` ignores the restart -> `a restart asks for device admin again, and the parent's line stays` fails.
 * - `noteAdminOn` keeps the choice -> `device admin turned on later ends the choice for this pairing` fails.
 * - `of` ignores the pairing -> `another pairing on the same phone starts without a choice` fails.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class SetupWithoutAdminTest {
    private val context: Context get() = RuntimeEnvironment.getApplication()

    private fun startPhone(boot: Int) = Settings.Global.putInt(context.contentResolver, "boot_count", boot)

    private fun rows(vararg missing: Grant, deviceId: String?): List<OnboardingPolicy.Row> =
        SetupWithoutAdmin.applyTo(context, OnboardingPolicy.rows { it !in missing }, deviceId)

    private fun refuseAndChoose(deviceId: String?, setupCompleted: Boolean = false): Boolean {
        SetupWithoutAdmin.noteRefused(context, deviceId)
        return SetupWithoutAdmin.choose(context, deviceId, setupCompleted)
    }

    @Before
    fun setUp() {
        SetupWithoutAdmin.clear(context)
        startPhone(5)
    }

    @Test
    fun `the setup finishes and blocking starts`() {
        assertFalse(OnboardingPolicy.canComplete(rows(Grant.DEVICE_ADMIN, deviceId = "a")))
        assertTrue(refuseAndChoose("a"))
        val rows = rows(Grant.DEVICE_ADMIN, deviceId = "a")
        assertTrue(OnboardingPolicy.canComplete(rows))
        assertFalse("the page still shows it as missing", rows.single { it.grant == Grant.DEVICE_ADMIN }.granted)
        assertFalse(
            FirstRunOrderPolicy.shouldSuppressEnforcement(
                paired = true,
                requiredGrantsReady = OnboardingPolicy.missingRequired(rows).isEmpty(),
                setupCompletedOnce = false,
            ),
        )
    }

    @Test
    fun `any second missing permission keeps the setup open`() {
        assertTrue(refuseAndChoose("a"))
        val others = Grant.entries.filter { it.required && it != Grant.DEVICE_ADMIN }
        val asked = OnboardingPolicy.rows { true }.map { it.grant }
        assertTrue(others.containsAll(listOf(Grant.ACCESSIBILITY, Grant.WEB_FILTER, Grant.LOCATION)))
        others.filter { it in asked }.forEach { grant ->
            assertEquals(listOf(grant), OnboardingPolicy.missingRequired(rows(Grant.DEVICE_ADMIN, grant, deviceId = "a")))
        }
    }

    @Test
    fun `without a refusal in front of us it can't be chosen`() {
        assertFalse(SetupWithoutAdmin.choose(context, "a", setupCompleted = false))
        SetupWithoutAdmin.noteRefused(context, "a")
        startPhone(6)
        assertFalse("the refusal was before the restart", SetupWithoutAdmin.choose(context, "a", setupCompleted = false))
        assertFalse(OnboardingPolicy.canComplete(rows(Grant.DEVICE_ADMIN, deviceId = "a")))
    }

    @Test
    fun `a phone that doesn't count its starts keeps device admin required`() {
        val state = State(deviceId = "a", refusedAtBoot = null, chosenAtBoot = null)
        assertFalse(SetupWithoutAdmin.mayChoose(state, boot = null, setupCompleted = false))
        assertFalse(SetupWithoutAdmin.holdsNow(state, boot = null))
    }

    @Test
    fun `a restart asks for device admin again, and the parent's line stays`() {
        assertTrue(refuseAndChoose("a"))
        startPhone(6)
        assertEquals(listOf(Grant.DEVICE_ADMIN), OnboardingPolicy.missingRequired(rows(Grant.DEVICE_ADMIN, deviceId = "a")))
        assertTrue(SetupWithoutAdmin.standsInPairing(context))
        assertTrue("refused again after the restart, with the setup finished", refuseAndChoose("a", setupCompleted = true))
        assertTrue(OnboardingPolicy.canComplete(rows(Grant.DEVICE_ADMIN, deviceId = "a")))
    }

    @Test
    fun `device admin turned on later ends the choice for this pairing`() {
        assertTrue(refuseAndChoose("a"))
        rows(deviceId = "a")
        assertFalse(SetupWithoutAdmin.standsInPairing(context))
        assertFalse(OnboardingPolicy.canComplete(rows(Grant.DEVICE_ADMIN, deviceId = "a")))
        assertFalse("it was on once in this pairing", refuseAndChoose("a"))
    }

    @Test
    fun `a setup that was finished with device admin can't leave it out later`() {
        assertFalse(refuseAndChoose("a", setupCompleted = true))
    }

    @Test
    fun `a choice made before pairing goes with this pairing`() {
        assertTrue(refuseAndChoose(null))
        assertTrue(OnboardingPolicy.canComplete(rows(Grant.DEVICE_ADMIN, deviceId = null)))
        assertFalse("nothing to report yet", SetupWithoutAdmin.standsInPairing(context))
        SetupWithoutAdmin.takeOverForPairing(context, "a", adminActive = false)
        assertTrue(OnboardingPolicy.canComplete(rows(Grant.DEVICE_ADMIN, deviceId = "a")))
        assertTrue(SetupWithoutAdmin.standsInPairing(context))
    }

    @Test
    fun `a pairing with device admin on has no choice`() {
        assertTrue(refuseAndChoose(null))
        SetupWithoutAdmin.takeOverForPairing(context, "a", adminActive = true)
        assertFalse(SetupWithoutAdmin.standsInPairing(context))
        assertFalse(refuseAndChoose("a"))
    }

    @Test
    fun `another pairing on the same phone starts without a choice`() {
        assertTrue(refuseAndChoose("a"))
        assertFalse(OnboardingPolicy.canComplete(rows(Grant.DEVICE_ADMIN, deviceId = "b")))
        SetupWithoutAdmin.takeOverForPairing(context, "b", adminActive = false)
        assertFalse(OnboardingPolicy.canComplete(rows(Grant.DEVICE_ADMIN, deviceId = "b")))
        assertFalse(SetupWithoutAdmin.standsInPairing(context))
        assertTrue(refuseAndChoose("b"))
        SetupWithoutAdmin.clear(context)
        assertFalse(OnboardingPolicy.canComplete(rows(Grant.DEVICE_ADMIN, deviceId = null)))
    }

    /** Mutant: drop one of the calls, or open the way without the PIN. */
    @Test
    fun `every place that decides about the setup uses it, and the way asks for the PIN`() {
        fun source(path: String) = File("src/main/java/com/familyshield/agent/$path").readText()
        val page = source("setup/PairingActivity.kt")
        assertTrue(page.contains(".let { SetupWithoutAdmin.applyTo(this, it, settings.deviceIdSync()) }"))
        assertTrue(source("services/AccessibilityMonitorService.kt").contains("SetupWithoutAdmin.applyTo(this, rows, deviceId)"))
        assertTrue(source("setup/BatteryExemptionWatchdog.kt").contains("SetupWithoutAdmin.applyTo(context, it, entry.agentSettings().deviceIdSync())"))
        assertTrue(source("security/GuardianAdminReceiver.kt").substringAfter("fun onEnabled").substringBefore("fun onDisableRequested").contains("SetupWithoutAdmin.noteAdminOn("))
        assertTrue(source("data/AgentSettings.kt").substringAfter("suspend fun clearPairing()").contains("SetupWithoutAdmin.clear(context)"))
        assertTrue(source("data/AgentSettings.kt").contains("SetupWithoutAdmin.takeOverForPairing(context, deviceId, adminActive)"))
        assertTrue(source("capabilities/CapabilityReporter.kt").contains("SetupWithoutAdmin.standsInPairing(context)"))
        assertTrue(page.contains("if (outcome == EnrolmentOutcome.STALE_KNOX_ADMIN) {\n            SetupWithoutAdmin.noteRefused("))
        assertEquals("only the refusal itself notes it", 1, page.split("SetupWithoutAdmin.noteRefused(").size - 1)
        assertTrue(page.contains("else -> requirePinWithStatus(TamperGuardActivity.REASON_SETTINGS) { pinVerified -> continueWithoutAdmin(pinVerified) }"))
        assertEquals("one caller, behind the PIN", 1, page.split("-> continueWithoutAdmin(").size - 1)
    }
}
