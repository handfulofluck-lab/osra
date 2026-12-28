package com.familyshield.agent.social

import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * #1580 / osra-security#107: Shared accessibility root resolver used by [SocialCapture] and [SearchCapture]
 * (both browser search and YouTube search) so every capture path handles null/foreign `rootInActiveWindow`
 * identically.
 *
 * Resolution order:
 *  1. Call [activeProvider]; accept only when `candidate.packageName == pkg` (foreign candidates are recycled).
 *  2. Fall back lazily to `event.source?.window?.root` (recycling `event.source` immediately and retaining the
 *     window only until [cleanup] runs), accepting ONLY when the window root's package also equals [pkg]
 *     (foreign window roots are recycled).
 */
internal object AccessibilityRootHelper {

    enum class RootTier(val wire: String) {
        ACTIVE("active"),
        EVENT_WINDOW("event_window"),
        NONE("none"),
    }

    fun rootProviderWithCleanup(
        event: AccessibilityEvent,
        pkg: String,
        activeProvider: () -> AccessibilityNodeInfo?,
        onTier: (RootTier) -> Unit = {},
    ): Pair<() -> AccessibilityNodeInfo?, () -> Unit> {
        val lifecycleLock = Any()
        var window: android.view.accessibility.AccessibilityWindowInfo? = null
        var closed = false
        val provider: () -> AccessibilityNodeInfo? = {
            val candidate = activeProvider()
            if (candidate?.packageName?.toString() == pkg) {
                onTier(RootTier.ACTIVE)
                candidate
            } else {
                candidate?.recycle()
                val fallback = synchronized(lifecycleLock) {
                    if (closed) {
                        null
                    } else {
                        if (window == null) {
                            window = runCatching {
                                val source = event.source
                                try {
                                    source?.window
                                } finally {
                                    source?.recycle()
                                }
                            }.getOrNull()
                        }
                        runCatching { window?.root }.getOrNull()
                    }
                }
                if (fallback != null && fallback.packageName?.toString() == pkg) {
                    onTier(RootTier.EVENT_WINDOW)
                    fallback
                } else {
                    runCatching { fallback?.recycle() }
                    onTier(RootTier.NONE)
                    null
                }
            }
        }
        val cleanup: () -> Unit = {
            synchronized(lifecycleLock) {
                closed = true
                runCatching { window?.recycle() }
                window = null
            }
        }
        return provider to cleanup
    }
}
