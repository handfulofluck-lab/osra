package com.familyshield.agent.services

import android.app.Notification
import android.media.AudioManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.service.notification.NotificationListenerService
import android.service.notification.NotificationListenerService.Ranking
import android.service.notification.NotificationListenerService.RankingMap
import android.service.notification.StatusBarNotification
import android.telecom.TelecomManager
import android.util.Log
import com.familyshield.agent.comms.CallTextListPolicy
import com.familyshield.agent.comms.CommsLogger
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.enforcement.CallAudioMode
import com.familyshield.agent.enforcement.EssentialPackages
import com.familyshield.agent.enforcement.IncomingRingWindow
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.social.MonitoredApps
import com.familyshield.agent.social.NotificationCapturePolicy
import com.familyshield.agent.social.PausedMissedCallDismissPolicy
import com.familyshield.agent.social.SocialScanQueue
import com.familyshield.agent.social.Direction
import com.familyshield.agent.social.TestChatCaptureGate
import com.familyshield.agent.social.TextRedaction
import com.familyshield.agent.social.WhatsAppCallPolicy
import com.familyshield.agent.social.WhatsAppCallTracker
import dagger.hilt.android.AndroidEntryPoint
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import javax.inject.Inject

/**
 * Plan 2.6 (second half), **Full build only** — see ADR-0016. This is the thin adapter the ADR
 * describes: it maps a `StatusBarNotification` to [NotificationCapturePolicy.Snapshot] and hands the
 * decision to the pure policy, then enqueues what the policy accepts into the existing scan queue with
 * `SOURCE_NOTIFICATION`. There is deliberately no logic here that the Play build lacks: the judgement
 * lives in `main`, and only the manifest declaration and this registration are flavor-specific, so the
 * Play artefact cannot receive a notification at all.
 *
 * **Roadmap 4.5 adds a second, content-free path:** a WhatsApp *call* is not scanned, it is a row in the
 * timeline. [WhatsAppCallTracker] turns the posted/changed/removed sequence into exactly one row per call and
 * this class buffers it through [CommsLogger], so a call survives an offline stretch like every other row and
 * is uploaded by the same flush. The call's **body is never read**: the snapshot carries the category, the
 * title (WhatsApp's own name for the caller) and the channel, and nothing else.
 *
 * The 5-second hold a refused call needs before it becomes an `unknown` row (no `missed_call` notice ever
 * arrives for an outgoing call) is a `Handler` timer here, because a timer is the platform's business. If the
 * service is destroyed inside those 5 seconds the row is lost; the cost is one row, and no wrong one.
 *
 * Consent (ADR-0008 §3) is checked before anything is read: a revoked agent keeps the listener bound
 * (the OS owns that switch) but records nothing.
 */
@AndroidEntryPoint
class NotificationCaptureService : NotificationListenerService() {

    @Inject lateinit var queue: SocialScanQueue
    @Inject lateinit var consentState: ConsentState
    @Inject lateinit var comms: CommsLogger

    /** Issue #1035: the parent's per-app monitoring switch, read at capture time like the Accessibility path. */
    @Inject lateinit var rules: RuleRepository

    /** Part of #1052: OS-assigned dialer, emergency-dialer, and launcher roles for missed-call dismissal exemptions. */
    @Inject lateinit var packageFacts: PackageFacts

    private var tracker = WhatsAppCallTracker()

    /**
     * Issue #1027: which lines of each notification have already been scanned. A WhatsApp burst updates one
     * notification and re-delivers it per message, so the capture path asks this what is new instead of
     * scanning the newest line only — 20 messages used to reach the server as 4 scans.
     */
    private val burst = NotificationCapturePolicy.BurstTracker()
    private val handler = Handler(Looper.getMainLooper())
    private val pausedMissedCallsDismissed = AtomicInteger(0)
    private val noticeSequence = AtomicLong(0L)
    private val liveNoticeTokens = ConcurrentHashMap<String, Long>()
    @Volatile private var destroyed = false

    /** Test seam for `NotificationListenerService.cancelNotification(key)`. */
    internal var noticeCanceller: (String) -> Unit = { key -> cancelNotification(key) }

    /** Test seam for content-free live shade re-verification before requesting removal. */
    internal var activeNoticesProvider: () -> Array<StatusBarNotification>? = {
        runCatching { activeNotifications }.getOrNull()
    }

    /** Test seam for count-only logging (issue #1052 condition 5: never log text, package, or contact). */
    internal var dismissCountLogger: (Int) -> Unit = { count ->
        Log.i(TAG, "paused_missed_call_dismiss_requested count=$count")
    }

    /** Emits the held rows whose missed-notice window has run out, then re-arms for whatever is left. */
    private val settleRunnable = Runnable { settle() }

    override fun onNotificationPosted(sbn: StatusBarNotification, rankingMap: RankingMap) {
        val key = sbn.key.orEmpty()
        if (key.isNotEmpty()) liveNoticeTokens.remove(key)
        val noticeToken = if (key.isNotEmpty()) noticeSequence.incrementAndGet() else 0L
        trackPlatformCallWindow(sbn, removed = false)
        if (!consentState.isPaused()) {
            val missedNotice = missedCallNoticeOf(sbn)
            trackWhatsAppCall(
                sbn = sbn,
                rankingMap = rankingMap,
                removed = false,
                missedNotice = missedNotice,
                noticeToken = noticeToken,
            )
        }
        capture(sbn, removed = false)
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification, rankingMap: RankingMap) {
        val key = sbn.key.orEmpty()
        if (key.isNotEmpty()) liveNoticeTokens.remove(key)
        // osra-security#43 (Ahmed B1): end the silent/DND incoming-call shade exemption as soon as the
        // trusted call notification is removed (declined, missed, or cancelled), keeping 45 s only as an upper bound.
        trackPlatformCallWindow(sbn, removed = true)
        // The scan policy drops removals (a swipe is not a message), but the call is made so the rule is
        // exercised on the real path instead of only in the unit suite. A call removal is the opposite: it
        // is where the duration comes from, so it goes to the tracker first.
        if (!consentState.isPaused()) trackWhatsAppCall(sbn, rankingMap, removed = true)
        capture(sbn, removed = true)
    }

    /**
     * osra-security#43 / osra-security#49: content-free call-window tracking for [IncomingRingWindow]. Reads
     * only package, key, category, and whether Decline / Hang-up extras are present — never title, text, or
     * caller identity.
     */
    private fun trackPlatformCallWindow(sbn: StatusBarNotification, removed: Boolean) {
        val pkg = sbn.packageName.orEmpty()
        if (pkg.isEmpty() || pkg == packageName) return
        val n = sbn.notification
        val category = n?.category
        val extras = if (removed) null else n?.extras
        val hasDecline = extras?.containsKey(EXTRA_DECLINE) == true && extras.get(EXTRA_DECLINE) != null
        val hasHangUp = extras?.containsKey(EXTRA_HANG_UP) == true && extras.get(EXTRA_HANG_UP) != null
        val defaultDialer = if (removed) null else {
            runCatching { getSystemService(TelecomManager::class.java)?.defaultDialerPackage }.getOrNull()
        }
        val mode = if (removed) CallAudioMode.NORMAL else {
            when (runCatching { getSystemService(AudioManager::class.java)?.mode }.getOrNull() ?: AudioManager.MODE_NORMAL) {
                AudioManager.MODE_NORMAL -> CallAudioMode.NORMAL
                AudioManager.MODE_RINGTONE -> CallAudioMode.RINGTONE
                AudioManager.MODE_IN_CALL -> CallAudioMode.IN_CALL
                AudioManager.MODE_IN_COMMUNICATION -> CallAudioMode.IN_COMMUNICATION
                else -> CallAudioMode.OTHER
            }
        }
        // osra-security#50: measure arrival on the monotonic clock (`elapsedRealtime`), never `sbn.postTime` or wall clock.
        trackCallWindowNotice(
            ownPackage = packageName,
            pkg = pkg,
            key = sbn.key,
            category = category,
            hasDecline = hasDecline,
            hasHangUp = hasHangUp,
            removed = removed,
            defaultDialer = defaultDialer,
            mode = mode,
            nowMs = SystemClock.elapsedRealtime(),
        )
    }

    override fun onDestroy() {
        destroyed = true
        liveNoticeTokens.clear()
        handler.removeCallbacks(settleRunnable)
        super.onDestroy()
    }

    private fun capture(sbn: StatusBarNotification, removed: Boolean) {
        if (consentState.isPaused()) return
        // Issue #1027: one notification can carry a whole burst; enqueue every line it has not produced yet.
        // Security review (osra-security#73): the gate runs inside capturesFor, *before* the tracker is given
        // anything — an ineligible chat must not leave its text in this service's memory. A removal releases
        // the key rather than being filtered before it can do that.
        val captures = NotificationCapturePolicy.capturesFor(
            snapshotOf(sbn, removed),
            burst,
            monitoringEnabled = { appKey -> rules.socialMonitoringEnabled(appKey) },
        ) { appKey, contact ->
            TestChatCaptureGate.allows(this, appKey, contact)
        }
        if (captures.isEmpty()) return
        queue.enqueueNotification(
            captures.map { capture ->
                SocialScanQueue.NotificationLine(
                    app = capture.appKey,
                    appPackage = sbn.packageName.orEmpty(),
                    contact = capture.contact,
                    text = capture.text,
                    redactedText = TextRedaction.redact(capture.text),
                    atMs = if (capture.postedAtMs > 0L) capture.postedAtMs else System.currentTimeMillis(),
                    occurrenceId = NotificationCapturePolicy.occurrenceIdOf(capture),
                    sourceIdentity = "notification:${capture.key}",
                    continuesTracked = capture.continuesTracked,
                    userId = capture.userId,
                    direction = capture.direction,
                )
            },
            isConsentPaused = consentState::isPaused,
        )
    }

    /**
     * Roadmap 4.5 + part of #1052: hand one WhatsApp notification to [WhatsAppCallTracker] and buffer whatever
     * row it decides. When a non-summary `CATEGORY_MISSED_CALL` notice arrives while the call list is on,
     * dismissal runs strictly in the [CommsLogger.recordCall] completion callback after Room commits — if
     * writing the parent's record fails, if the notice is replaced or removed before completion, or if the
     * live shade state cannot be verified, the notice stays.
     */
    private fun trackWhatsAppCall(
        sbn: StatusBarNotification,
        rankingMap: RankingMap?,
        removed: Boolean,
        missedNotice: PausedMissedCallDismissPolicy.Notice? = null,
        noticeToken: Long = 0L,
    ) {
        if (MonitoredApps.appKeyFor(sbn.packageName.orEmpty()) != WHATSAPP_KEY) return
        if (!callListOn()) return
        val now = System.currentTimeMillis()
        val snapshot = whatsAppSnapshotOf(sbn, rankingMap)
        if (!removed && !TestChatCaptureGate.allows(this, WHATSAPP_KEY, snapshot.title)) return
        val rows = if (removed) tracker.removed(snapshot.key, now) else tracker.posted(snapshot, now)
        val allowedRows = rows.filter { TestChatCaptureGate.allows(this, WHATSAPP_KEY, it.contact) }
        val trackedMissedNotice = if (
            !removed &&
            missedNotice != null &&
            noticeToken != 0L &&
            missedNotice.category == PausedMissedCallDismissPolicy.CATEGORY_MISSED_CALL &&
            !missedNotice.isGroupSummary
        ) {
            missedNotice
        } else {
            null
        }
        if (trackedMissedNotice != null) {
            if (allowedRows.isNotEmpty()) {
                liveNoticeTokens[trackedMissedNotice.key] = noticeToken
                val remaining = AtomicInteger(allowedRows.size)
                val allSaved = AtomicBoolean(true)
                allowedRows.forEach { row ->
                    comms.recordCall(row, now) { saved ->
                        if (!saved) allSaved.set(false)
                        if (remaining.decrementAndGet() == 0) {
                            val outcome = if (allSaved.get()) {
                                PausedMissedCallDismissPolicy.RecordOutcome.WRITTEN
                            } else {
                                PausedMissedCallDismissPolicy.RecordOutcome.FAILED
                            }
                            handler.post {
                                maybeDismissPausedMissedCall(
                                    notice = trackedMissedNotice,
                                    expectedToken = noticeToken,
                                    recordOutcome = outcome,
                                )
                            }
                        }
                    }
                }
            }
            scheduleSettle()
            return
        }
        allowedRows.forEach { comms.recordCall(it, now) }
        scheduleSettle()
    }

    /**
     * Part of #1052: request dismissal of a paused missed-call notice only when:
     * 1. the key has neither been replaced nor removed while the parent record was saving,
     * 2. the current live notice in `activeNotifications` can be read content-free and still matches, and
     * 3. [PausedMissedCallDismissPolicy.shouldDismiss] approves the live notice under current pause/consent/rules.
     * Logs only a count (`paused_missed_call_dismiss_requested`).
     */
    internal fun maybeDismissPausedMissedCall(
        notice: PausedMissedCallDismissPolicy.Notice,
        expectedToken: Long,
        recordOutcome: PausedMissedCallDismissPolicy.RecordOutcome,
    ): Boolean {
        if (destroyed) return false
        if (expectedToken == 0L || !liveNoticeTokens.remove(notice.key, expectedToken)) return false
        if (notice.postTimeMs <= 0L) return false
        val currentSbn = activeNoticesProvider()?.firstOrNull { it.key == notice.key } ?: return false
        val currentNotice = missedCallNoticeOf(currentSbn)
        if (currentNotice.postTimeMs <= 0L || currentNotice.postTimeMs != notice.postTimeMs) return false
        if (currentNotice.packageId != notice.packageId) return false
        val shouldDismiss = PausedMissedCallDismissPolicy.shouldDismiss(
            notice = currentNotice,
            internetPaused = rules.isInternetPaused(),
            consentPaused = consentState.isPaused(),
            recordOutcome = recordOutcome,
            alwaysAllowedApps = rules.cachedRules()?.alwaysAllowedApps?.toSet().orEmpty(),
            packageFacts = packageFacts,
        )
        if (!shouldDismiss) return false
        val cancelled = runCatching { noticeCanceller(currentNotice.key) }.isSuccess
        if (!cancelled) return false
        dismissCountLogger(pausedMissedCallsDismissed.incrementAndGet())
        return true
    }

    /** #1372: these calls are read for the parent's list only. While it is off, a call that was being followed is forgotten. */
    private fun callListOn(): Boolean {
        if (rules.socialMonitoringEnabled(CallTextListPolicy.KEY)) return true
        tracker = WhatsAppCallTracker()
        return false
    }

    private fun scheduleSettle() {
        handler.removeCallbacks(settleRunnable)
        val deadline = tracker.nextDeadlineMs() ?: return
        handler.postDelayed(settleRunnable, (deadline - System.currentTimeMillis()).coerceAtLeast(0L))
    }

    private fun settle() {
        val now = System.currentTimeMillis()
        if (consentState.isPaused() || !callListOn()) return
        tracker.settle(now)
            .filter { TestChatCaptureGate.allows(this, WHATSAPP_KEY, it.contact) }
            .forEach { comms.recordCall(it, now) }
        scheduleSettle()
    }

    companion object {
        private const val TAG = "NotificationCaptureSvc"
        private const val WHATSAPP_KEY = "whatsapp"
        private const val EXTRA_DECLINE = "android.declineIntent"
        private const val EXTRA_HANG_UP = "android.hangUpIntent"

        /**
         * Part of #1052: content-free notice extraction for [PausedMissedCallDismissPolicy].
         * Reads only package, key, category, group-summary flag, clearable flag, and ongoing flag —
         * never `extras`, `title`, `text`, `bigText`, or `tickerText`.
         */
        fun missedCallNoticeOf(sbn: StatusBarNotification): PausedMissedCallDismissPolicy.Notice {
            val n: Notification? = sbn.notification
            val flags = n?.flags ?: 0
            return PausedMissedCallDismissPolicy.Notice(
                packageId = sbn.packageName.orEmpty(),
                key = sbn.key.orEmpty(),
                category = n?.category,
                isGroupSummary = (flags and Notification.FLAG_GROUP_SUMMARY) != 0,
                isClearable = sbn.isClearable,
                isOngoing = (flags and Notification.FLAG_ONGOING_EVENT) != 0,
                postTimeMs = sbn.postTime,
            )
        }

        internal fun trackCallWindowNotice(
            ownPackage: String,
            pkg: String,
            key: String?,
            category: String?,
            hasDecline: Boolean,
            hasHangUp: Boolean,
            removed: Boolean,
            defaultDialer: String?,
            mode: CallAudioMode,
            nowMs: Long,
        ) {
            if (pkg.isEmpty() || pkg == ownPackage) return
            val isCall = category == Notification.CATEGORY_CALL
            if (removed) {
                IncomingRingWindow.recordRemovedNotice(pkg = pkg, key = key, isCall = isCall, nowMs = nowMs)
                return
            }
            val isMissedCall = category == Notification.CATEGORY_MISSED_CALL
            if (!isCall && !isMissedCall) return
            IncomingRingWindow.recordPostedNotice(
                pkg = pkg,
                key = key,
                isCall = isCall,
                isMissedCall = isMissedCall,
                hasDecline = hasDecline,
                hasHangUp = hasHangUp,
                mode = mode,
                nowMs = nowMs,
                fromTrustedSource = IncomingRingWindow.fromTrustedSource(
                    pkg = pkg,
                    defaultDialer = defaultDialer,
                    platformInCallUi = EssentialPackages.inCallUi,
                ),
            )
        }

        /** The platform-to-policy mapping ADR-0016 calls the only unverified line; kept tiny on purpose. */
        fun snapshotOf(sbn: StatusBarNotification, removed: Boolean = false): NotificationCapturePolicy.Snapshot {
            val n: Notification? = sbn.notification
            val extras: Bundle? = n?.extras
            val isSummary = n != null && (n.flags and Notification.FLAG_GROUP_SUMMARY) != 0
            // Issue #1027: the burst decodes once, here, so the lines, times and senders cannot drift apart.
            val entries = NotificationCapturePolicy.entriesOf(extras?.get(Notification.EXTRA_MESSAGES))
            return NotificationCapturePolicy.Snapshot(
                packageId = sbn.packageName.orEmpty(),
                key = sbn.key.orEmpty(),
                isGroupSummary = isSummary,
                groupKey = n?.group,
                category = n?.category,
                title = extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString(),
                text = extras?.getCharSequence(Notification.EXTRA_TEXT)?.toString(),
                bigText = extras?.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString(),
                messages = entries.map { it.text?.toString() },
                messageTimesMs = entries.map { it.atMs },
                messageSenders = entries.map { it.sender?.toString() },
                conversationTitle = extras?.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE)?.toString(),
                isRemoved = removed,
                postedAtMs = sbn.postTime,
                userId = userOf(sbn.key),
                selfPersonId = selfPersonIdOf(extras),
                messageSenderIds = entries.map { it.senderId },
                messageExplicitSelf = entries.map { it.isExplicitSelf },
                hasMessagingSelf = hasMessagingSelfOf(extras),
            )
        }

        @Suppress("DEPRECATION")
        private fun messagingSelfPersonOf(extras: Bundle?): android.app.Person? {
            if (extras == null) return null
            return when {
                android.os.Build.VERSION.SDK_INT >= 33 ->
                    extras.getParcelable(Notification.EXTRA_MESSAGING_PERSON, android.app.Person::class.java)
                android.os.Build.VERSION.SDK_INT >= 28 ->
                    extras.getParcelable(Notification.EXTRA_MESSAGING_PERSON) as? android.app.Person
                else -> null
            }
        }

        private fun selfPersonIdOf(extras: Bundle?): String? =
            NotificationCapturePolicy.stablePersonId(messagingSelfPersonOf(extras))

        @Suppress("DEPRECATION")
        private fun hasMessagingSelfOf(extras: Bundle?): Boolean {
            if (extras == null) return false
            if (messagingSelfPersonOf(extras) != null) return true
            return !extras.getCharSequence(Notification.EXTRA_SELF_DISPLAY_NAME).isNullOrBlank()
        }

        /**
         * Roadmap 4.5: the fields a call needs — **no text, no big text, no messages**, so the call path cannot
         * carry content even by accident. `importance` and `channelId` are the two signals the Flip4 capture
         * showed for "answered"; both may be absent, and the tracker then falls back to the unknown row.
         */
        fun whatsAppSnapshotOf(
            sbn: StatusBarNotification,
            rankingMap: RankingMap? = null,
        ): WhatsAppCallPolicy.Snapshot {
            val n: Notification? = sbn.notification
            val ranking = Ranking()
            val ranked = rankingMap?.getRanking(sbn.key.orEmpty(), ranking) == true
            return WhatsAppCallPolicy.Snapshot(
                packageId = sbn.packageName.orEmpty(),
                key = sbn.key.orEmpty(),
                category = n?.category,
                title = n?.extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString(),
                postedAtMs = sbn.postTime,
                // `getUser()` is a `UserHandle` whose `getIdentifier()` is not in the public SDK, so the profile
                // id is read from the key's first field — the same string the row's identity already uses.
                userId = userOf(sbn.key),
                importance = if (ranked) ranking.importance else null,
                // API 26 is the minimum, so the channel is always there; a null still means "not told".
                channelId = n?.channelId,
            )
        }

        /**
         * The Android profile a notification belongs to, from the first field of its key.
         *
         * `StatusBarNotification.getKey()` is `user|package|id|tag|uid` on the platform, and
         * `UserHandle.getIdentifier()` is not in the public SDK — so the key, which is already the row's
         * identity, is also where the profile comes from. Pairing a missed notice with its ring needs it; a
         * missing or unparsable field is treated as the main profile rather than dropping the call.
         */
        private fun userOf(key: String?): Int = key?.substringBefore('|')?.toIntOrNull() ?: 0

    }
}
