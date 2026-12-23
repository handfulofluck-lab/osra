package com.familyshield.agent.services

/**
 * The one window of the strip (osra-security#161), and the truth about whether it is gone.
 *
 * Android can refuse to remove a window. It then counts as still there: its view and height are kept, no second one
 * is added, it lets every touch through, and [clear] is tried again. Kept free of Android types for the JVM tests.
 */
internal class StripWindow<V : Any>(private val ops: Ops<V>, private val say: (String) -> Unit) {
    interface Ops<V> {
        fun add(height: Int): V
        fun resize(view: V, height: Int)
        fun remove(view: V)
        fun isAttached(view: V): Boolean
        fun letTouchesThrough(view: V, height: Int)
    }

    var view: V? = null
        private set
    var height = 0
        private set

    /** A removal failed and the window is still there. The caller must keep calling [clear]. */
    var leftover = false
        private set

    fun place(target: Int) {
        if (leftover && !clear()) return
        val current = view
        if (current != null) {
            if (height == target) return
            runCatching { ops.resize(current, target) }.onSuccess { height = target }.onFailure { clear() }
            return
        }
        runCatching { ops.add(target) }
            .onSuccess {
                view = it
                height = target
                say("strip shown")
            }
            .onFailure { say("strip: add failed") }
    }

    /** True when no window is left. One that was already gone counts as gone; when in doubt it is still there. */
    fun clear(): Boolean {
        val current = view ?: return true
        runCatching { ops.remove(current) }
        if (runCatching { ops.isAttached(current) }.getOrDefault(true)) {
            leftover = true
            val open = runCatching { ops.letTouchesThrough(current, height) }.isSuccess
            say("strip: remove failed, still attached, touches through=$open")
            return false
        }
        view = null
        height = 0
        leftover = false
        say("strip removed")
        return true
    }
}
