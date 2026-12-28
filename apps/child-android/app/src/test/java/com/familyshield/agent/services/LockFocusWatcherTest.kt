package com.familyshield.agent.services

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * #741 AL01 E06, Codex's review of 81af0379: a LockActivity view listener attached by [LockFocusWatcher] must not
 * reach the service after the service is torn down.
 *
 * Mutants (each fails a test here):
 * - drop `if (closed) return` from [LockFocusWatcher.onLockFocusChanged] (the 81af0379 behaviour: the listener
 *   called `onFocusLost` unconditionally) -> a focus loss after [LockFocusWatcher.close] still calls the service.
 * - drop `lockFocus.close()` from `AccessibilityMonitorService.onDestroy`, or move it after the follow-up
 *   cancellation -> the wiring test fails.
 */
class LockFocusWatcherTest {

    @Test
    fun `a focus loss reaches the service while open and never after close`() {
        var calls = 0
        val watcher = LockFocusWatcher(onFocusLost = { calls += 1 })

        watcher.onLockFocusChanged(false)
        assertEquals(1, calls)
        assertTrue(watcher.lockUnfocused)
        watcher.onLockFocusChanged(true)
        assertEquals("regaining focus never calls the service", 1, calls)
        assertFalse(watcher.lockUnfocused)

        watcher.onLockFocusChanged(false)
        assertEquals(2, calls)
        watcher.close()
        assertFalse("close resets the unfocused state", watcher.lockUnfocused)

        watcher.onLockFocusChanged(false)
        watcher.onLockFocusChanged(true)
        watcher.onLockFocusChanged(false)
        assertEquals("a former listener cannot enqueue a follow-up after teardown", 2, calls)
        assertFalse(watcher.lockUnfocused)
    }

    @Test
    fun `service teardown closes the watcher before it cancels the queued shade work`() {
        val source = source("apps/child-android/app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt")
        val destroy = source.substringAfter("override fun onDestroy() {")
        val unregister = destroy.indexOf("application.unregisterActivityLifecycleCallbacks(lockFocus)")
        val close = destroy.indexOf("lockFocus.close()")
        val cancel = destroy.indexOf("shadeFollowUp?.let { ringRecheckHandler.removeCallbacks(it) }")
        assertTrue(unregister >= 0 && close > unregister && cancel > close)
        val watcher = source("apps/child-android/app/src/main/java/com/familyshield/agent/services/LockFocusWatcher.kt")
        val closeBody = watcher.substringAfter("internal fun close() {").substringBefore("override fun onActivityDestroyed(")
        assertTrue(closeBody.contains("removeOnWindowFocusChangeListener(listener)"))
        assertTrue(closeBody.contains("listeners.clear()"))
        assertTrue(watcher.contains("if (closed || activity !is LockActivity || listeners.containsKey(activity)) return"))
    }

    private fun source(relative: String): String {
        var dir: File? = File("").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        error("source not found: $relative")
    }
}
