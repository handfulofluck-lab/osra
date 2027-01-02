package com.familyshield.agent.social

import com.familyshield.agent.enforcement.EssentialPackages
import com.familyshield.agent.enforcement.PackageFacts

/**
 * Part of #1052 (Option 1, Full build only): while the parent has paused the internet, dismiss a
 * monitored chat app's `CATEGORY_MISSED_CALL` shade notice strictly **after** the parent's call
 * record has been written, so the child cannot tap "Call back" in the shade to queue an automatic
 * reconnect call for when the internet resumes.
 *
 * Pure policy in `src/main` so both Play and Full JVM suites test every boundary without an Android
 * runtime; only Full's `NotificationCaptureService` invokes it (Play has no notification listener,
 * ADR-0016 §4).
 *
 * Content-free by construction: [Notice] carries no title, text, bigText, messages, or extras.
 */
object PausedMissedCallDismissPolicy {

    /** Mirrors `android.app.Notification.CATEGORY_MISSED_CALL` without an Android framework import. */
    const val CATEGORY_MISSED_CALL: String = "missed_call"

    /** Content-free notification metadata needed for the dismissal decision; carries no text. */
    data class Notice(
        val packageId: String,
        val key: String,
        val category: String?,
        val isGroupSummary: Boolean,
        val isClearable: Boolean,
        val isOngoing: Boolean,
        val postTimeMs: Long = 0L,
    )

    /** Result of recording the call for the parent's timeline before any dismissal is considered. */
    enum class RecordOutcome {
        /** Parent missed-call row was written to local Room storage. */
        WRITTEN,

        /** No parent missed-call row was written (untracked app or parent call list off); notice must stay. */
        NOT_TRACKED,

        /** Expected parent missed-call row could not be formed or written; the notice must stay. */
        FAILED,
    }

    /**
     * Returns true iff [notice] should be dismissed from the shade now.
     *
     * Rules (issue #1052 Option 1, hardened per security review on #2570):
     * 1. Parent record first: only [RecordOutcome.WRITTEN] may dismiss; both [RecordOutcome.FAILED]
     *    and [RecordOutcome.NOT_TRACKED] keep the notice so a call is never hidden from both parent
     *    and child.
     * 2. Positive chat-app allow-list: [notice.packageId] must map to a real monitored chat/social app
     *    in [MonitoredApps.APP_KEYS] (never `"sms"`, never unknown apps or third-party caller-ID apps).
     * 3. Only while `internetPaused` is true and `consentPaused` is false.
     * 4. Only `CATEGORY_MISSED_CALL`, clearable, non-ongoing, non-blank key.
     * 5. Never a `FLAG_GROUP_SUMMARY` notice, so the app's own group summary stays intact when one
     *    child notice of several is removed.
     * 6. Never an always-allowed app, never a phone/dialer/emergency/essential app, never `android`.
     */
    fun shouldDismiss(
        notice: Notice,
        internetPaused: Boolean,
        consentPaused: Boolean,
        recordOutcome: RecordOutcome,
        alwaysAllowedApps: Set<String>,
        packageFacts: PackageFacts,
    ): Boolean {
        if (!internetPaused) return false
        if (consentPaused) return false
        if (recordOutcome != RecordOutcome.WRITTEN) return false
        if (notice.key.isBlank()) return false
        val pkg = notice.packageId.trim()
        if (pkg.isEmpty() || pkg == EssentialPackages.FRAMEWORK_PACKAGE) return false
        val appKey = MonitoredApps.appKeyFor(pkg)
        if (appKey == null || appKey !in MonitoredApps.APP_KEYS) return false
        if (notice.category != CATEGORY_MISSED_CALL) return false
        if (notice.isGroupSummary) return false
        if (!notice.isClearable || notice.isOngoing) return false
        if (pkg in alwaysAllowedApps) return false
        if (EssentialPackages.isEssential(pkg, packageFacts)) return false
        return true
    }
}
