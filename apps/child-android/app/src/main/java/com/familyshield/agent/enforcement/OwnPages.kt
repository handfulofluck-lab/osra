package com.familyshield.agent.enforcement

/**
 * Which page of our own is in front, told by its own name. A part of a page (a panel, a dialog) announces itself too; its
 * name never takes the place of the page's name.
 */
object OwnPages {
    private const val PAGES = "com.familyshield.agent."

    fun isPage(className: String?): Boolean = className != null && className.startsWith(PAGES)

    /** The name to keep for our own package after a window of ours has announced itself as [announced]. */
    fun nameToKeep(known: String?, announced: String?, lockShowing: Boolean): String? = when {
        isPage(announced) -> announced
        lockShowing -> LockEnforcementPolicy.LOCK_ACTIVITY_CLASS
        else -> known
    }

    /** So long after Lock's page was left the windows are read once more. */
    const val LOOK_AFTER_MS = 300L

    /** One look for each time that Lock's page was left, and never a chain of them. */
    class LeftLock {
        private var asked = false

        /** True = look once, [LOOK_AFTER_MS] from now. */
        fun lookIsDue(ownClass: String?, lockShowing: Boolean): Boolean {
            if (lockShowing || ownClass != LockEnforcementPolicy.LOCK_ACTIVITY_CLASS) {
                asked = false
                return false
            }
            return !asked.also { asked = true }
        }

        /** The service is gone: the next one starts anew. */
        fun forget() {
            asked = false
        }

        companion object {
            /** What the look found: Lock comes back only over a page of ours. Other apps are judged by their own events. */
            fun lockComesBack(activePackage: String?, ownPackage: String, ownClass: String?, lockShowing: Boolean): Boolean =
                !lockShowing && activePackage == ownPackage && ownClass == LockEnforcementPolicy.LOCK_ACTIVITY_CLASS
        }
    }
}
