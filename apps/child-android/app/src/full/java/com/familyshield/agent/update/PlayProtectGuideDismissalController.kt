package com.familyshield.agent.update

/**
 * #1646: pure lifecycle & dismissal attribution state machine for [PlayProtectUpdateGuideActivity].
 *
 * Keeps cancellation attribution strictly scoped to genuine explicit user actions ("Not now" or
 * system Back) on a **displayed** guide, at most once per displayed guide instance:
 * - Missing confirmation input (`hasConfirmationIntent == false`): guide is never displayed ->
 *   finishes with 0 dismissal reports.
 * - System installer launch error (`launchInstaller()` throws or returns false): OS/OEM launch
 *   failure, not a user choice -> finishes with 0 dismissal reports and 0 confirmation-prompt marks.
 * - Non-user finish or configuration recreation (`onDestroy(isFinishing = true|false)`): never
 *   synthesizes a dismissal report.
 * - Repeated explicit callbacks (`onNotNow` / `onBack` called multiple times): idempotent, reports
 *   at most once at the guide boundary.
 *
 * Guide-boundary reporting is intentionally separate from local per-version claim deduplication in
 * [FullUpdateState.claimDeclinedAlert] and server-side Parent alert delivery.
 */
internal class PlayProtectGuideDismissalController(
    private val targetVersion: Long,
    private val sessionId: Int,
) {
    private var displayed: Boolean = false
    private var installerLaunchAttempted: Boolean = false
    private var dismissedReported: Boolean = false

    val isDisplayed: Boolean
        get() = displayed

    /**
     * Validates required confirmation input during `onCreate`.
     * Returns `true` when the guide will be displayed; returns `false` and invokes [onFinish]
     * without reporting a dismissal when confirmation input is missing.
     */
    fun onCreate(
        hasConfirmationIntent: Boolean,
        onFinish: () -> Unit,
    ): Boolean {
        if (!hasConfirmationIntent) {
            displayed = false
            onFinish()
            return false
        }
        displayed = true
        return true
    }

    /**
     * Handles an explicit user dismissal ("Not now" button or `BackHandler`) on a displayed guide.
     * Emits at most one guide-boundary dismissal report and finishes the activity.
     */
    fun onExplicitDismiss(
        onReportDismissed: (targetVersion: Long, reason: String) -> Unit,
        onFinish: () -> Unit,
    ) {
        if (displayed && !installerLaunchAttempted && !dismissedReported) {
            dismissedReported = true
            onReportDismissed(targetVersion, FullUpdateResultPolicy.REASON_GUIDE_DISMISSED)
        }
        onFinish()
    }

    /**
     * Handles an explicit "Continue" tap: launches the system installer confirmation once and
     * records `markConfirmationPrompted` only on success when [sessionId] >= 0. A launch error
     * exits cleanly without attributing a user dismissal.
     */
    fun onContinue(
        launchInstaller: () -> Boolean,
        onMarkConfirmationPrompted: (sessionId: Int, targetVersion: Long) -> Unit,
        onFinish: () -> Unit,
    ) {
        if (!displayed || installerLaunchAttempted || dismissedReported) {
            onFinish()
            return
        }
        installerLaunchAttempted = true
        val launched = runCatching { launchInstaller() }.getOrDefault(false)
        if (launched && sessionId >= 0) {
            onMarkConfirmationPrompted(sessionId, targetVersion)
        }
        onFinish()
    }

    /**
     * Tears down local display state without ever reporting a user dismissal, so missing-input
     * finishes, non-user finishes, and configuration recreations cannot fabricate `update_declined`.
     */
    fun onDestroy(@Suppress("UNUSED_PARAMETER") isFinishing: Boolean) {
        displayed = false
    }
}
