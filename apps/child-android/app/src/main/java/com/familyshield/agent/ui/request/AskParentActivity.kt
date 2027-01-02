package com.familyshield.agent.ui.request

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.view.WindowCompat
import androidx.lifecycle.lifecycleScope
import com.familyshield.agent.R
import com.familyshield.agent.commands.VisibleScreens
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.RuleEngine
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.enforcement.RequestDecisionNotifier
import com.familyshield.agent.enforcement.RequestReplyPolicy
import com.familyshield.agent.enforcement.TimeRequestNoticePolicy
import com.familyshield.agent.enforcement.TimeRequestNoticeStore
import com.familyshield.agent.enforcement.TimeRequestReply
import com.familyshield.agent.enforcement.TimeRequestReplyKind
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.ui.theme.OsraTheme
import dagger.hilt.android.AndroidEntryPoint
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.UUID
import javax.inject.Inject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * C-03 Ask a parent (#1179): standalone calm Compose activity for requesting +15 or +30 minutes
 * of whole-day screen time (G2/G3, no per-app scope, no child note per #1185, idempotent dedupe key).
 *
 * K31 #1196 findings addressed:
 * - Launched from C-02 `BlockActivity` when daily-limit extra time can be asked for.
 * - Sets `SENT` and writes the 2-hour pending preference ONLY after `api.postInternalAlert` succeeds;
 *   failures keep the screen retryable without latching the 2-hour window.
 * - Expired pending state clears automatically, and `clearPendingRequest` clears on unpair/re-pair.
 * - Isolates numeric minutes via `AskParentPolicy.ltrIsolate(...)` in both preview and pending strings.
 */
@AndroidEntryPoint
class AskParentActivity : ComponentActivity() {

    @Inject lateinit var api: ApiService
    @Inject lateinit var settings: AgentSettings
    @Inject lateinit var rules: RuleRepository

    // #1486 review (Codex): one identity per request, reused by retries of that send, cleared once answered.
    private var sendAttempt by mutableStateOf<TimeRequestAttempt?>(null)
    private var sendState by mutableStateOf(AskSendState.IDLE)
    private var uiCopy by mutableStateOf<AskParentCopy?>(null)
    private var liveReply by mutableStateOf<TimeRequestReply?>(null)

    private val rulesChangedListener: () -> Unit = {
        runOnUiThread {
            if (!isFinishing && !isDestroyed) {
                recheckTimeReply(liveGrantedMinutes = null)
            }
        }
    }

    private val timeGrantListener: (Int) -> Unit = { grantedMinutes ->
        runOnUiThread {
            if (!isFinishing && !isDestroyed) {
                recheckTimeReply(liveGrantedMinutes = grantedMinutes)
            }
        }
    }

    override fun onStart() {
        super.onStart()
        visible.started()
        rules.addRulesChangedListener(rulesChangedListener)
        RequestDecisionNotifier.addTimeGrantListener(timeGrantListener)
    }

    override fun onStop() {
        rules.removeRulesChangedListener(rulesChangedListener)
        RequestDecisionNotifier.removeTimeGrantListener(timeGrantListener)
        visible.stopped()
        super.onStop()
    }

    override fun onResume() {
        super.onResume()
        recheckTimeReply(liveGrantedMinutes = null)
    }

    private fun recheckTimeReply(liveGrantedMinutes: Int?) {
        val pendingMinutes = pendingRequestMinutes()
        val pendingAtMs = pendingRequestSentAtMs()
        val nowMs = System.currentTimeMillis()
        val pendingFromPrefs = pendingMinutes != null &&
            pendingAtMs > 0L &&
            (nowMs - pendingAtMs) < PENDING_WINDOW_MS
        val waiting = pendingFromPrefs || sendState == AskSendState.SENT
        val effectiveSentAtMs = if (pendingAtMs > 0L) pendingAtMs else nowMs
        val baselineBonus = pendingBaselineBonusMinutes()
        val currentBonus = maxOf(
            rules.bonusMinutesTodaySnapshot(),
            rules.cachedRules()?.bonusMinutesToday ?: 0,
        )
        val decisions = rules.cachedRules()?.recentRequestDecisions.orEmpty()
        val resolved = RequestReplyPolicy.resolveTimeRequestReply(
            isWaiting = waiting,
            pendingSentAtMs = effectiveSentAtMs,
            baselineBonusMinutes = baselineBonus,
            currentBonusMinutes = currentBonus,
            decisions = decisions,
            liveGrantedMinutes = liveGrantedMinutes,
            excludedDecisionKeys = pendingSeenDecisionKeys(),
            activeRequestId = pendingRequestId(),
        )
        if (resolved != null && resolved.kind != TimeRequestReplyKind.WAITING) {
            val activeReqId = pendingRequestId()
            val matchedKeys = TimeRequestNoticePolicy.matchingDecisionKeys(
                decisions = decisions,
                activeRequestId = activeReqId,
                pendingSentAtMs = effectiveSentAtMs,
                excludedDecisionKeys = pendingSeenDecisionKeys(),
                shownKind = resolved.kind,
            )
            if (matchedKeys.isNotEmpty()) {
                TimeRequestNoticeStore.markHandledInForeground(this, activeReqId, matchedKeys)
            }
            clearPendingRequest(this)
            sendState = AskSendState.IDLE
            sendAttempt = null
            liveReply = resolved
        } else if (!pendingFromPrefs && sendState == AskSendState.SENT && liveGrantedMinutes == null) {
            // Pending prefs were cleared externally (e.g. bonus_time arrived while activity paused).
            sendState = AskSendState.IDLE
            sendAttempt = null
            if (currentBonus > baselineBonus) {
                liveReply = TimeRequestReply(
                    kind = TimeRequestReplyKind.GRANTED,
                    grantedMinutes = currentBonus - baselineBonus,
                )
            }
        }
        uiCopy = buildCopy()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        requestWindowFeature(android.view.Window.FEATURE_NO_TITLE)
        super.onCreate(savedInstanceState)
        actionBar?.hide()
        WindowCompat.setDecorFitsSystemWindows(window, false)

        uiCopy = buildCopy()
        setContent {
            val darkTheme = isSystemInDarkTheme()
            SideEffect {
                val controller = WindowCompat.getInsetsController(window, window.decorView)
                controller.isAppearanceLightStatusBars = !darkTheme
                controller.isAppearanceLightNavigationBars = !darkTheme
            }
            OsraTheme.OsraTheme(darkTheme = darkTheme) {
                val currentCopy = uiCopy ?: buildCopy()
                AskParentScreen(
                    copy = currentCopy,
                    sendState = sendState,
                    lockedMinutes = sendAttempt?.minutes,
                    onSend = { minutes -> sendRequest(minutes) },
                    onClose = { finish() },
                )
            }
        }
    }

    private fun buildCopy(): AskParentCopy {
        val adultNames = rules.cachedRules()?.adultNames.orEmpty()
        val joinTwo: (String, String) -> String = { a, b -> getString(R.string.adults_join_two, a, b) }
        val joinThree: (String, String, String) -> String = { a, b, c -> getString(R.string.adults_join_three, a, b, c) }
        val adultsAddressing = AskParentPolicy.formatAdults(
            names = adultNames,
            fallback = getString(R.string.c03_adults_fallback_addressing),
            joinTwo = joinTwo,
            joinThree = joinThree,
        )
        val adultsSpeaking = AskParentPolicy.formatAdults(
            names = adultNames,
            fallback = getString(R.string.c03_adults_fallback_speaking),
            joinTwo = joinTwo,
            joinThree = joinThree,
        )
        val currentBonus = maxOf(
            rules.bonusMinutesTodaySnapshot(),
            rules.cachedRules()?.bonusMinutesToday ?: 0,
        )
        val hasDailyLimit = rules.cachedRules()?.let {
            RuleEngine.effectiveDailyLimitMinutes(it.screenTime, LocalDateTime.now(), currentBonus) != null
        } ?: false
        val pendingMinutes = pendingRequestMinutes()
        val pendingAtMs = pendingRequestSentAtMs()
        val nowMs = System.currentTimeMillis()
        val pendingActive = pendingMinutes != null &&
            pendingAtMs > 0L &&
            (nowMs - pendingAtMs) < PENDING_WINDOW_MS
        if (!pendingActive && (pendingMinutes != null || pendingAtMs > 0L)) {
            clearPendingRequest(this)
        }

        val options = listOf(
            AskDurationOptionUi(
                minutes = 15,
                amountLabel = getString(R.string.c03_option_15_amount),
                previewSentence = getString(
                    R.string.c03_preview_sentence,
                    AskParentPolicy.ltrIsolate("15"),
                ),
            ),
            AskDurationOptionUi(
                minutes = 30,
                amountLabel = getString(R.string.c03_option_30_amount),
                previewSentence = getString(
                    R.string.c03_preview_sentence,
                    AskParentPolicy.ltrIsolate("30"),
                ),
            ),
            AskDurationOptionUi(
                minutes = 60,
                amountLabel = getString(R.string.c03_option_60_amount),
                previewSentence = getString(R.string.c03_preview_sentence_1h),
            ),
        )

        val sentTimeStr = if (pendingActive && pendingAtMs > 0L) {
            AskParentPolicy.ltrIsolate(
                Instant.ofEpochMilli(pendingAtMs)
                    .atZone(ZoneId.systemDefault())
                    .toLocalTime()
                    .format(HH_MM),
            )
        } else {
            AskParentPolicy.ltrIsolate(
                Instant.now().atZone(ZoneId.systemDefault()).toLocalTime().format(HH_MM),
            )
        }
        val isolatedPendingMins = AskParentPolicy.ltrIsolate((pendingMinutes ?: 15).toString())
        val pendingTitleText = if (pendingMinutes == 60) {
            getString(R.string.c03_pending_title_1h)
        } else {
            getString(R.string.c03_pending_title, isolatedPendingMins)
        }

        val resolvedReply = liveReply?.takeIf { it.kind != TimeRequestReplyKind.WAITING }
        val replyTitle = when (resolvedReply?.kind) {
            TimeRequestReplyKind.GRANTED -> {
                val mins = resolvedReply.grantedMinutes?.takeIf { it > 0 }
                if (mins != null) {
                    getString(R.string.c03_reply_granted_title, AskParentPolicy.ltrIsolate(mins.toString()))
                } else {
                    getString(R.string.c03_reply_granted_generic_title)
                }
            }
            TimeRequestReplyKind.DECLINED -> getString(R.string.c03_reply_declined_title)
            else -> null
        }
        val replyLine = when (resolvedReply?.kind) {
            TimeRequestReplyKind.GRANTED -> getString(R.string.c03_reply_granted_line)
            TimeRequestReplyKind.DECLINED -> getString(R.string.c03_reply_declined_line)
            else -> null
        }

        return AskParentCopy(
            title = getString(R.string.c03_title, adultsSpeaking),
            closeLabel = getString(R.string.c03_close),
            questionLabel = getString(R.string.c03_question_label),
            options = options,
            previewEyebrow = getString(R.string.c03_preview_eyebrow, adultsAddressing),
            goesToLine = getString(R.string.c03_goes_to, adultsAddressing),
            sendButtonLabel = getString(R.string.c03_send_request),
            sendingButtonLabel = getString(R.string.c03_sending),
            sendFailedLine = getString(R.string.c03_send_failed),
            pendingTitle = pendingTitleText,
            pendingWaitingBadge = getString(R.string.c03_waiting_reply),
            pendingSentLine = getString(R.string.c03_sent_to_line, adultsSpeaking, sentTimeStr),
            noDailyLimitLine = getString(R.string.c03_no_daily_limit),
            footerHonestNote = getString(R.string.c03_footer_honest),
            hasDailyLimit = hasDailyLimit,
            alreadyPending = pendingActive,
            replyKind = resolvedReply?.kind,
            replyTitle = replyTitle,
            replyLine = replyLine,
        )
    }

    private fun sendRequest(minutes: Int) {
        if (sendState == AskSendState.SENDING || sendState == AskSendState.SENT) return
        // #1486 review (Codex): a retry of the same send keeps its dedupe token, request id and seen-replies
        // snapshot, so a POST the server already stored stays matched; a new request starts a fresh attempt.
        val attempt = AskParentPolicy.attemptForSend(
            current = sendAttempt,
            requestedMinutes = minutes,
            seenDecisionKeys = RequestReplyPolicy.timeDecisionKeys(rules.cachedRules()?.recentRequestDecisions.orEmpty()),
        ) { UUID.randomUUID().toString() }
        sendAttempt = attempt
        val requestId = attempt.requestId
        val seenBeforeSend = attempt.seenDecisionKeys
        // A retry sends the attempt's own duration, never a tile picked after the failure.
        val normalized = attempt.minutes
        val payload = AskParentPolicy.buildTimeRequest(
            requestedMinutes = normalized,
            idempotencyToken = attempt.idempotencyToken,
            requestId = requestId,
        )
        sendState = AskSendState.SENDING
        val period = settings.consentPeriodSync()
        lifecycleScope.launch {
            val result = withContext(Dispatchers.IO) {
                runCatching {
                    api.postInternalAlert(
                        AlertDto(
                            childId = settings.childId(),
                            deviceId = settings.deviceId(),
                            severity = "info",
                            category = "app_blocked",
                            title = payload.title,
                            body = payload.body,
                            metadata = payload.metadata,
                            dedupeKey = payload.dedupeKey,
                            consentPeriod = period,
                        ),
                    )
                }
            }
            result.onSuccess {
                liveReply = null
                val sentAtMs = System.currentTimeMillis()
                val baseline = maxOf(
                    rules.bonusMinutesTodaySnapshot(),
                    rules.cachedRules()?.bonusMinutesToday ?: 0,
                )
                recordPendingRequest(normalized, sentAtMs, baseline, seenBeforeSend, requestId)
                TimeRequestNoticeStore.recordRequestSent(this@AskParentActivity, requestId, sentAtMs, seenBeforeSend)
                uiCopy = buildCopy()
                sendState = AskSendState.SENT
            }.onFailure { err ->
                Log.w(TAG, "C-03 time request POST failed; leaving retryable", err)
                sendState = AskSendState.FAILED
            }
        }
    }

    private fun prefs() = applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    private fun recordPendingRequest(
        minutes: Int,
        sentAtMs: Long,
        baselineBonusMinutes: Int,
        seenDecisionKeys: Set<String>,
        requestId: String,
    ) {
        prefs().edit()
            .putInt(KEY_PENDING_MINUTES, minutes)
            .putLong(KEY_PENDING_SENT_AT, sentAtMs)
            .putInt(KEY_BASELINE_BONUS, baselineBonusMinutes)
            .putStringSet(KEY_SEEN_DECISIONS, HashSet(seenDecisionKeys))
            .putString(KEY_REQUEST_ID, requestId)
            .apply()
    }

    private fun pendingRequestId(): String? = prefs().getString(KEY_REQUEST_ID, null)

    private fun pendingSeenDecisionKeys(): Set<String> =
        prefs().getStringSet(KEY_SEEN_DECISIONS, null)?.toSet().orEmpty()

    private fun pendingRequestMinutes(): Int? {
        val v = prefs().getInt(KEY_PENDING_MINUTES, -1)
        return v.takeIf { it > 0 }
    }

    private fun pendingRequestSentAtMs(): Long = prefs().getLong(KEY_PENDING_SENT_AT, 0L)

    private fun pendingBaselineBonusMinutes(): Int = prefs().getInt(KEY_BASELINE_BONUS, 0)

    companion object {
        private const val TAG = "AskParentActivity"
        private const val PREFS_NAME = "osra_c03_request_v1"
        private const val KEY_PENDING_MINUTES = "pending_minutes"
        private const val KEY_PENDING_SENT_AT = "pending_sent_at_ms"
        private const val KEY_BASELINE_BONUS = "baseline_bonus_minutes"
        private const val KEY_SEEN_DECISIONS = "seen_decision_keys"
        private const val KEY_REQUEST_ID = "pending_request_id"
        private const val PENDING_WINDOW_MS = 2L * 60L * 60L * 1000L
        private val HH_MM: DateTimeFormatter = DateTimeFormatter.ofPattern("HH:mm", Locale.US)

        private val visible = VisibleScreens()

        /** True while this screen is visible; the block screen is not raised again over it (#741 AB01/AB05). */
        val isShowing: Boolean
            get() = visible.isShowing

        fun intent(context: Context): Intent =
            Intent(context, AskParentActivity::class.java)

        fun clearPendingRequest(context: Context) {
            context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .clear()
                .apply()
        }
    }
}
