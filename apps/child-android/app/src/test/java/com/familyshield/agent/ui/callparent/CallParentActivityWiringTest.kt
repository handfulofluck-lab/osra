package com.familyshield.agent.ui.callparent

import java.io.File
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * JVM source wiring checks for the two Android activities; the project has no Robolectric runner.
 * The dial decisions and presentation values themselves are exercised by [CallParentPolicyTest].
 */
class CallParentActivityWiringTest {

    private val pairing by lazy { source("setup/PairingActivity.kt") }
    private val block by lazy { source("enforcement/BlockActivity.kt") }

    @Test
    fun `C01 and C02 read current cached parent contacts when call parent is clicked`() {
        // Mutant: snapshot contacts during composition, or leave either callback on the empty dialer.
        for ((screen, activity) in listOf("C01" to pairing, "C02" to block)) {
            assertTrue("$screen must route its Call a parent callback through the contact policy",
                activity.contains("onCallParent = ::openParentDialer"))
            val body = activity.substringAfter("private fun openParentDialer()")
                .substringBefore("private fun openDialer(")
            assertTrue("$screen must read the repository cache inside the click handler",
                body.contains("rules.cachedRules()?.parentCall?.contacts.orEmpty()"))
            assertTrue("$screen must apply the 0/1/2-contact decision",
                body.contains("CallParentPolicy.decide("))
            assertTrue("$screen must dial the one selected number without presentation formatting",
                body.contains("is CallParentDecision.Dial -> openDialer(decision.phoneE164)"))
            assertTrue("$screen must show both contacts when the policy returns a chooser",
                body.contains("is CallParentDecision.Choose -> callParentChoices = decision.contacts"))
        }
    }

    @Test
    fun `shared chooser returns the selected raw contact and reuses approved labels`() {
        // Mutant: pass presentation text to the dialer, or add a second screen-specific chooser.
        for ((screen, activity, title, close) in listOf(
            Quad("C01", pairing, "c01_call_parent", "c01_close"),
            Quad("C02", block, "c02_call_parent", "c02_rules_close"),
        )) {
            val chooser = activity.substringAfter("CallParentChooser(")
            assertTrue("$screen must render the shared chooser with the policy's contacts",
                chooser.contains("contacts = callParentChoices"))
            assertTrue("$screen must use its existing Call a parent title",
                chooser.contains("title = stringResource(R.string.$title)"))
            assertTrue("$screen must use its existing Close label",
                chooser.contains("closeLabel = stringResource(R.string.$close)"))
            assertTrue("$screen must dial the raw phoneE164 from the contact tapped",
                chooser.contains("onContactSelected = { contact ->") &&
                    chooser.contains("openDialer(contact.phoneE164)"))
        }

        val chooserFile = locate("app/src/main/java/com/familyshield/agent/ui/callparent/CallParentChooser.kt")
        assertTrue("C01 and C02 must share one Material3 chooser", chooserFile.isFile)
        val chooser = chooserFile.readText()
        assertTrue(chooser.contains("AlertDialog("))
        assertTrue(chooser.contains("CallParentPolicy.presentation(contact)"))
        assertTrue(chooser.contains("onContactSelected(contact)"))
    }

    @Test
    fun `parent and generic dialers stay on ACTION_DIAL with a new task and no call permission path`() {
        // Mutant: switch to ACTION_CALL, drop NEW_TASK, or unconditionally assign a null URI.
        for ((screen, activity) in listOf("C01" to pairing, "C02" to block)) {
            val body = activity.substringAfter("private fun openDialer(phoneE164: String? = null)")
                .substringBefore("\n    }")
            assertTrue("$screen must retain ACTION_DIAL", body.contains("Intent(Intent.ACTION_DIAL)"))
            assertTrue("$screen must retain FLAG_ACTIVITY_NEW_TASK",
                body.contains("Intent.FLAG_ACTIVITY_NEW_TASK"))
            assertTrue("$screen must add a URI only for a selected raw number",
                body.contains("phoneE164?.let") && body.contains("CallParentPolicy.dialUri(it)"))
            assertFalse("$screen must never place a call directly",
                activity.contains("Intent.ACTION_CALL") || activity.contains("android.intent.action.CALL") ||
                    activity.contains("android.Manifest.permission.CALL_PHONE"))
        }
    }

    @Test
    fun `C02 Messages and calls keeps the empty generic dialer fallback`() {
        // Mutant: route the generic still-open fallback through parent contacts or remove its dial action.
        val body = block.substringAfter("private fun openStillOpenTarget(pkg: String?)")
            .substringBefore("private fun openParentDialer()")
        assertTrue(body.contains("if (pkg.isNullOrBlank())"))
        assertTrue(body.contains("openDialer()"))
        assertFalse(body.contains("openParentDialer()"))
    }

    private data class Quad(val screen: String, val activity: String, val title: String, val close: String)

    private fun source(relative: String): String =
        locate("app/src/main/java/com/familyshield/agent/$relative").readText()

    private fun locate(relative: String): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate
            dir = dir.parentFile
        }
        return File(File(System.getProperty("user.dir") ?: "."), relative)
    }
}
