package com.familyshield.agent.setup

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Source pins for the permission-guide wiring (#1514): the guide can never swallow a permission step.
 * The guide activity is Full-only, so it is read from src/full.
 */
class PermissionGuideWiringTest {
    private fun src(path: String): String {
        val f = listOf(File(path), File("app/$path")).firstOrNull { it.isFile } ?: File(path)
        return f.readText()
    }

    private val pairing by lazy { src("src/main/java/com/familyshield/agent/setup/PairingActivity.kt") }
    private val guide by lazy { src("src/full/java/com/familyshield/agent/setup/PermissionGuideActivity.kt") }

    @Test fun `pending grant survives recreation`() {
        assertTrue(pairing.contains("outState.putString(KEY_PENDING_GUIDE_GRANT"))
        assertTrue(pairing.contains("savedInstanceState?.getString(KEY_PENDING_GUIDE_GRANT)"))
    }

    @Test fun `the guide result always launches the grant once`() {
        val cb = pairing.substringAfter("private val guideLauncher").substringBefore("\n    }\n")
        assertTrue(cb.contains("PermissionGuideGate.grantAfterGuide("))
        assertEquals(1, Regex("triggerGrant\\(").findAll(cb).count())
        assertTrue(!cb.contains("resultCode"))
    }

    @Test fun `every guide exit returns the grant`() {
        assertTrue(guide.contains("setResult(RESULT_OK, Intent().putExtra(PermissionGuideGate.EXTRA_GRANT, grant))"))
        for (hook in listOf("fun onContinue() = done()", "fun onSkip() = done()", "override fun onReceivedError(", "override fun onRenderProcessGone(")) {
            assertTrue("missing $hook", guide.contains(hook))
        }
        val gone = guide.substringAfter("override fun onRenderProcessGone(").substringBefore("return true")
        assertTrue(gone.contains("done()"))
        val err = guide.substringAfter("override fun onReceivedError(").substringBefore("\n            }\n")
        assertTrue(err.contains("isForMainFrame") && err.contains("done()"))
    }

    @Test fun `loads the canonical bundled asset with network blocked`() {
        assertTrue(guide.contains("\"file:///android_asset/permission_guide/guide.html\""))
        assertTrue(guide.contains("blockNetworkLoads = true"))
        assertTrue(guide.contains("shouldOverrideUrlLoading(v: WebView, r: WebResourceRequest): Boolean = true"))
    }
}
