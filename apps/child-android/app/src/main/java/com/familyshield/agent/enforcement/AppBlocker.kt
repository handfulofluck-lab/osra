package com.familyshield.agent.enforcement

import com.familyshield.agent.data.WindowReason
import android.content.Context
import android.content.Intent
import dagger.hilt.android.qualifiers.ApplicationContext
import java.util.UUID
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Shows the full-screen block overlay (BlockActivity) for a package, debounced to once per
 * 2 s per package, and never for the agent's own package or an [EssentialPackages] screen (prevents
 * overlay loops and an unusable phone, issue #165).
 *
 * The caller passes the package resolved from the window in front, not a raw event package
 * (`EssentialPackages.foregroundPackage`): the overlay's subtitle names that screen, and on the Flip4
 * the Home event's own package is the framework, which would both mislabel and mis-decide it.
 */
@Singleton
class AppBlocker @Inject constructor(
    @ApplicationContext private val context: Context,
    private val packageFacts: PackageFacts,
) {
    private val lock = Any()
    private val lastShownMs = HashMap<String, Long>()

    /** The package and id of the last raise, so [raiseAgain] can repeat it as the same attempt. */
    private var lastRaise: Pair<String, String>? = null

    /**
     * Shows the "blocked by your parent" screen for [pkg], naming [window] when the block came from a
     * routine, bedtime or school hours (#473). A null window keeps the screen exactly as it was.
     */
    fun showBlockScreen(pkg: String, window: WindowReason? = null) = show(pkg, BlockActivity.REASON_BLOCKED, window)

    /** Shows the "daily limit reached" screen for [pkg]. */
    fun showTimeLimitScreen(pkg: String) = show(pkg, BlockActivity.REASON_TIME_LIMIT)

    /**
     * #741 AB01/AB05: the one extra raise after our own Home buried the screen ([BlockRaiseCheckPolicy]). It
     * carries the id of the raise it repeats, so the parent's attempt count grows by one, not two.
     */
    fun raiseAgain(pkg: String, blocked: Boolean, window: WindowReason?) {
        val raiseId = synchronized(lock) { lastRaise?.takeIf { it.first == pkg }?.second } ?: return
        clearDebounce(pkg)
        if (blocked) {
            show(pkg, BlockActivity.REASON_BLOCKED, window, raiseId)
        } else {
            show(pkg, BlockActivity.REASON_TIME_LIMIT, raiseId = raiseId)
        }
    }

    fun showFilterRecovery(pkg: String) = show(pkg, BlockActivity.REASON_FILTER_LOST)

    /** Clears the debounce timestamp for [pkg] so the overlay can be immediately reshown (AND-04). */
    fun clearDebounce(pkg: String) {
        synchronized(lock) {
            lastShownMs.remove(pkg)
        }
    }

    private fun show(
        pkg: String,
        reason: String,
        window: WindowReason? = null,
        raiseId: String = UUID.randomUUID().toString(),
    ) {
        if (pkg.isBlank() || pkg == context.packageName) return
        // Issue #165: an essential screen gets no overlay at all — not the launcher, the system UI or
        // the dialer/emergency surfaces, whatever rule answered BLOCK. The decision path already
        // exempts the static set; this check adds the OS-assigned HOME/dialer roles, which is what
        // covers an OEM launcher or dialer the table has never heard of.
        if (EssentialPackages.isEssential(pkg, packageFacts)) return
        synchronized(lock) {
            val now = System.currentTimeMillis()
            // NOTE: purge stale entries so the map cannot grow unboundedly over weeks of uptime.
            if (lastShownMs.size > MAX_TRACKED_PACKAGES) {
                val it = lastShownMs.entries.iterator()
                while (it.hasNext()) {
                    if (now - it.next().value > DEBOUNCE_MS) it.remove()
                }
            }
            val last = lastShownMs[pkg] ?: 0L
            // NOTE: a backwards system clock (now < last) must not suppress the overlay forever.
            if (now - last in 0 until DEBOUNCE_MS) return
            lastShownMs[pkg] = now
            lastRaise = pkg to raiseId
        }
        val intent = Intent(context, BlockActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .putExtra(BlockActivity.EXTRA_PACKAGE, pkg)
            .putExtra(BlockActivity.EXTRA_REASON, reason)
            .putExtra(BlockActivity.EXTRA_RAISE_ID, raiseId)
        // Issue #473: the extras exist only when a window fired. An older screen that never reads them
        // is unaffected, and the screen shows today's copy when they are absent.
        if (window != null) {
            intent.putExtra(BlockActivity.EXTRA_WINDOW_KIND, window.kind.name)
            intent.putExtra(BlockActivity.EXTRA_WINDOW_ENDS, window.endsAt)
            window.name?.let { intent.putExtra(BlockActivity.EXTRA_WINDOW_NAME, it) }
        }
        runCatching { context.startActivity(intent) }
    }

    companion object {
        private const val DEBOUNCE_MS = 2_000L
        private const val MAX_TRACKED_PACKAGES = 200
    }
}
