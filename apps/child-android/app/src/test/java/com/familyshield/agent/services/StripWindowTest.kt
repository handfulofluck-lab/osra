package com.familyshield.agent.services

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** osra-security#161: the strip is only called gone when it is gone (Codex and lead, 23 Dec 2026). */
class StripWindowTest {
    private val said = mutableListOf<String>()

    private inner class Screen : StripWindow.Ops<String> {
        val attached = mutableListOf<String>()
        var failRemovals = 0
        var refuseThrough = false
        var added = 0
        var through = 0
        override fun add(height: Int) = "strip ${++added}".also { attached += it }
        override fun resize(view: String, height: Int) = Unit
        override fun remove(view: String) {
            if (failRemovals > 0) { failRemovals--; error("refused") }
            check(attached.remove(view)) { "not attached" }
        }
        override fun isAttached(view: String) = view in attached
        override fun letTouchesThrough(view: String, height: Int) { check(!refuseThrough); through++ }
    }

    private val screen = Screen()
    private val window = StripWindow(screen) { said += it }

    /** Mutant: drop the reference after a failed removal, and the strip stays for good while the log says it went. */
    @Test
    fun `a failed removal keeps the window, says so, lets touches through, and the next try cleans up`() {
        window.place(80)
        screen.failRemovals = 1
        assertFalse(window.clear())
        assertTrue(window.leftover)
        assertEquals("strip 1", window.view)
        assertEquals(80, window.height)
        assertEquals(1, screen.through)
        assertFalse("no false success", "strip removed" in said)

        assertTrue(window.clear())
        assertTrue(screen.attached.isEmpty())
        assertNull(window.view)
        assertFalse(window.leftover)
        assertEquals(1, said.count { it == "strip removed" })
    }

    /** Mutant: add without clearing first, and two strips are on the screen. */
    @Test
    fun `no second window while the first may still be there`() {
        window.place(80)
        screen.failRemovals = 2
        window.clear()
        window.place(80)
        assertEquals(listOf("strip 1"), screen.attached)
        window.place(80)
        assertEquals("the old one is gone first, then a new one that takes touches", listOf("strip 2"), screen.attached)
        assertFalse(window.leftover)
    }

    @Test
    fun `a window that is already gone counts as removed`() {
        window.place(80)
        screen.attached.clear()
        assertTrue(window.clear())
        assertNull(window.view)
        assertTrue("strip removed" in said)
    }

    @Test
    fun `a refused touch change is reported and does not stop the clean-up`() {
        window.place(80)
        screen.failRemovals = 1
        screen.refuseThrough = true
        assertFalse(window.clear())
        assertTrue(said.last().endsWith("touches through=false"))
        assertTrue(window.clear())
    }

    /** Mutant: cancel the timer in `close` and post nothing, and a leftover strip outlives the service. */
    @Test
    fun `close and refresh both try again by themselves`() {
        val strip = source()
        val close = strip.substringAfter("fun close() {").substringBefore("\n    }")
        assertTrue(close.indexOf("remove()", close.indexOf("main.removeCallbacks(recheck)")) > 0)
        val remove = strip.substringAfter("private fun remove() {").substringBefore("\n    }")
        assertTrue(remove.contains("if (!window.clear()) main.postDelayed(recheck, StatusBarStripPolicy.RECHECK_MS)"))
        val refresh = strip.substringAfter("fun refresh() {").substringBefore("\n    }")
        assertTrue("a closed strip still cleans up", refresh.contains("if (closed || activity == null ||"))
        assertEquals("only StripWindow removes it", 1, Regex("removeViewImmediate").findAll(strip).count())
    }

    private fun source(): String {
        val relative = "apps/child-android/app/src/main/java/com/familyshield/agent/services/StatusBarStrip.kt"
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText().replace("\r\n", "\n")
            dir = dir.parentFile
        }
        throw AssertionError("not found: $relative")
    }
}
