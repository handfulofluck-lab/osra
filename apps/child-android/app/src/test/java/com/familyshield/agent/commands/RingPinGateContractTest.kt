package com.familyshield.agent.commands

import com.familyshield.agent.enforcement.LockEnforcementPolicy
import com.familyshield.agent.telemetry.EnforcementScreenTracker
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

/**
 * Contract for [com.familyshield.agent.security.TamperGuardRingActivity]: the ring screen opens its
 * own non-exported PIN gate subclass inside the application's task (#734), separate from
 * [com.familyshield.agent.security.TamperGuardActivity] so an earlier in-task PIN gate cannot
 * absorb Stop, and registered across every own-screen policy table.
 *
 * Mutants:
 * - Launch `TamperGuardActivity` from `RingActivity` again -> [ring screen launches its dedicated PIN gate subclass] fails.
 * - Give `TamperGuardRingActivity` an empty `taskAffinity` or export it -> [manifest keeps the ring PIN gate private and in the app task] fails.
 * - Drop `TamperGuardRingActivity` from `RingReentryPolicy`, `LockEnforcementPolicy`, or `EnforcementScreenTracker`
 *   -> [every own-screen policy recognises the ring PIN gate] fails.
 */
class RingPinGateContractTest {

    private val manifest by lazy { parse(source("app/src/main/AndroidManifest.xml")) }
    private val ringSource by lazy { source("app/src/main/java/com/familyshield/agent/commands/RingActivity.kt").readText() }
    private val subclassSource by lazy { source("app/src/main/java/com/familyshield/agent/security/TamperGuardRingActivity.kt").readText() }

    @Test
    fun `manifest keeps the ring PIN gate private and in the app task`() {
        val entry = activity(".security.TamperGuardRingActivity")
        assertEquals("must not be exported", "false", entry.getAttribute("android:exported"))
        assertEquals("must stay out of recents", "true", entry.getAttribute("android:excludeFromRecents"))
        assertEquals("must reuse its own instance", "singleTask", entry.getAttribute("android:launchMode"))
        assertEquals("must not enter split screen", "false", entry.getAttribute("android:resizeableActivity"))
        assertEquals("must not enter picture-in-picture", "false", entry.getAttribute("android:supportsPictureInPicture"))
        assertFalse(
            "must stay in the app's task with RingActivity (#734), with no separate taskAffinity",
            entry.hasAttribute("android:taskAffinity"),
        )
    }

    @Test
    fun `ring screen launches its dedicated PIN gate subclass`() {
        assertTrue(
            "TamperGuardRingActivity must inherit TamperGuardActivity",
            subclassSource.contains("class TamperGuardRingActivity : TamperGuardActivity()"),
        )
        assertTrue(
            "RingActivity must launch TamperGuardRingActivity",
            ringSource.contains("Intent(this@RingActivity, TamperGuardRingActivity::class.java)"),
        )
        assertTrue(
            "RingActivity must still pass REASON_RING",
            ringSource.contains("TamperGuardActivity.REASON_RING"),
        )
        assertFalse(
            "RingActivity must not launch TamperGuardActivity directly",
            ringSource.contains("TamperGuardActivity::class.java"),
        )
    }

    @Test
    fun `every own-screen policy recognises the ring PIN gate`() {
        val cls = "com.familyshield.agent.security.TamperGuardRingActivity"
        val ownPkg = "com.osratech.child"
        assertTrue("RingReentryPolicy must leave the ring PIN gate uncovered", RingReentryPolicy.isRingScreen(ownPkg, cls, ownPkg))
        assertTrue("LockEnforcementPolicy must protect the ring PIN gate", cls in LockEnforcementPolicy.PROTECTED_OWN_CLASSES)
        assertTrue("LockEnforcementPolicy must treat the ring PIN gate as exempt", LockEnforcementPolicy.isExemptOwnClass(cls))
        assertTrue("EnforcementScreenTracker must treat the ring PIN gate as free", EnforcementScreenTracker.isFreeScreen(cls))
    }

    private fun activity(nameSuffix: String): Element {
        val activities = manifest.getElementsByTagName("activity")
        for (index in 0 until activities.length) {
            val element = activities.item(index) as Element
            if (element.getAttribute("android:name").endsWith(nameSuffix)) return element
        }
        throw AssertionError("AndroidManifest.xml declares no activity ending with $nameSuffix")
    }

    private fun source(relative: String): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }

    private fun parse(file: File): Element {
        val factory = DocumentBuilderFactory.newInstance().apply { isNamespaceAware = false }
        return factory.newDocumentBuilder().parse(file).documentElement
    }
}
