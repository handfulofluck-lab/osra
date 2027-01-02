package com.familyshield.agent.services

/**
 * Roadmap 5.8 (#353): how often [LocationService] talks to the server while the phone sits idle.
 *
 * Measured on the Flip4 with #346's counter, an idle phone sent 22 to 24 requests per 10 minutes,
 * awake or dozing, against a budget of 3. All three calls came from this service's loops, and a
 * foreground service keeps its network in Doze, so Doze changed nothing. The rules here bring the
 * idle cost to about 2 per 10 minutes:
 *
 *  - **Commands poll.** The server answers `GET /v1/devices/:id/commands` with `X-Poll-After`:
 *    600 s when it can wake this phone by push, 60 s otherwise (`services/api/src/lib/pollCadence.ts`).
 *    The agent honours it, clamped to [MIN_POLL_MS]..[MAX_POLL_MS], and polls at least every
 *    [INTERACTIVE_POLL_CAP_MS] while the screen is on, so a lost push still costs a child using the
 *    phone at most a minute. A missing or unreadable header (an older server) means [DEFAULT_POLL_MS],
 *    which is the old behaviour. While a lock or a pause is up it is [RESTRICTED_POLL_MS] instead
 *    (#673): those states are short, and a parent lifting one is waiting in front of the phone.
 *  - **Live activity** (Feature #29) is posted only while the screen is on, plus once on the first
 *    tick after it turns off, so the parent's "now using" line ends on "idle" instead of the last app.
 *  - **Stationary location** is flushed when the oldest buffered ping, or the last upload, is
 *    [STATIONARY_FLUSH_AGE_MS] old: two 5-minute fixes per request, one request per 10 minutes. Moving, `locate_now`, a consent pause (nothing is sent, what is in memory is stored) and
 *    a batch waiting in Room after a failed upload flush on the next tick, as before.
 *  - **A phone that rests** runs that tick late, because its processor sleeps. So the flush is also decided when a
 *    position arrives and when a contact with the server ends ([shouldFlushWhileAwake], #2335).
 *  - **The WorkManager poll** ([workerShouldPoll]) skips its periodic run while this service is
 *    running; a push-woken run still fetches.
 *
 * Pure so the rules are JVM-tested ([IdleCadenceTest]); [LocationServiceCadenceWiringTest] pins that
 * the service's loops go through them.
 */
object IdleCadence {

    /** Response header the server sets on the commands poll. Must match `POLL_AFTER_HEADER` in the API. */
    const val POLL_AFTER_HEADER: String = "X-Poll-After"

    /** The cadence when the server says nothing: the 60 s poll this service always had. */
    const val DEFAULT_POLL_MS: Long = 60L * 1000L

    /** Floor for a server-sent value, so a bad header cannot turn the poll into a busy loop. */
    const val MIN_POLL_MS: Long = 30L * 1000L

    /** Ceiling for a server-sent value: a lost push is never more than 15 minutes from a poll. */
    const val MAX_POLL_MS: Long = 15L * 60L * 1000L

    /** While the screen is on the poll runs at least this often, whatever the server says. */
    const val INTERACTIVE_POLL_CAP_MS: Long = 60L * 1000L

    /**
     * Issue #673: the interval while a lock or a pause is up, whatever the server says.
     *
     * The Flip4 run of 12 Nov timed `resume_internet` round 1 at 52.4 s: a paused phone shows the
     * overlay, so the screen is on, so the [INTERACTIVE_POLL_CAP_MS] rule gave a poll every 60 s and the
     * resume waited for it while the push that should have woken the phone was late. Both restricted
     * states are short and are exactly when a late push hurts, so they are polled ten times faster.
     * The idle budget (≤ 3 requests per 10 min, #353) is a statement about an *idle* phone: with no
     * restriction nothing here applies.
     *
     * The cost, stated rather than hidden: a phone left locked for an hour now sends up to 360 polls in
     * it, against the two an idle phone sends in ten minutes. That is the trade #673 asks for — a
     * restriction is a state a parent is watching, not an idle phone.
     *
     * Deliberately below [MIN_POLL_MS]: that floor exists so a bad `X-Poll-After` header cannot turn
     * the poll into a busy loop, and this value is ours, not the server's.
     */
    const val RESTRICTED_POLL_MS: Long = 10L * 1000L

    /** While one revoked answer awaits confirmation, keep the next poll inside UnlinkPolicy's stale window. */
    const val REVOCATION_PENDING_POLL_CAP_MS: Long = 65L * 1000L

    /** How often the poll loop wakes to check [pollDue]; a tick with nothing due sends nothing. */
    const val POLL_TICK_MS: Long = 15L * 1000L

    /**
     * A stationary batch goes up when its oldest ping has waited this long, or when the last upload is
     * this long ago (#1867). Counting only from the oldest ping made it one upload every 15 minutes: the
     * first ping after an upload comes up to 5 minutes later, and the parent's newest position was up to
     * 16 minutes old before the next one arrived.
     */
    const val STATIONARY_FLUSH_AGE_MS: Long = 10L * 60L * 1000L

    /**
     * #2335: at most one upload starts in this time, whatever asks for it. Without it a phone on the move would send
     * every position on its own. A little under the 60 s tick, so that a tick is never skipped for being early.
     */
    const val MIN_UPLOAD_GAP_MS: Long = 55L * 1000L

    /**
     * #2335: how much earlier than [STATIONARY_FLUSH_AGE_MS] a phone at rest may send. On a
     * sleeping phone the next chance is minutes away, so a position that comes 9 min 58 s after the last upload
     * must not wait for the one after it.
     */
    const val EARLY_FLUSH_MS: Long = 60L * 1000L

    /**
     * Parses `X-Poll-After` (whole seconds) into milliseconds, clamped to [MIN_POLL_MS]..[MAX_POLL_MS].
     * Anything else (absent, empty, not a number, zero or negative) is [DEFAULT_POLL_MS].
     */
    fun pollAfterMs(header: String?): Long {
        val seconds = header?.trim()?.toLongOrNull() ?: return DEFAULT_POLL_MS
        if (seconds <= 0L) return DEFAULT_POLL_MS
        // Clamp the seconds before multiplying: a huge header must not overflow into a short poll.
        val ms = if (seconds >= MAX_POLL_MS / 1000L) MAX_POLL_MS else seconds * 1000L
        return ms.coerceIn(MIN_POLL_MS, MAX_POLL_MS)
    }

    /**
     * The interval that applies right now: [RESTRICTED_POLL_MS] while a lock or a pause is up, else the
     * server's, capped while the screen is on.
     *
     * @param restricted a lock, a pause or a paused internet is active ([com.familyshield.agent.enforcement.LockState.isActive]).
     *   A restriction wins over both the server and the screen: a parent who just asked for the phone
     *   to stop is the parent most likely to ask again in seconds.
     * @param revocationPending one revoked answer awaits confirmation; cap the interval below UnlinkPolicy's
     *   stale window while composing with the existing interactive cap and leaving ordinary cadence unchanged.
     */
    fun effectivePollMs(
        serverPollMs: Long,
        interactive: Boolean,
        restricted: Boolean = false,
        revocationPending: Boolean = false,
    ): Long = when {
        restricted -> RESTRICTED_POLL_MS
        interactive -> minOf(serverPollMs, INTERACTIVE_POLL_CAP_MS)
        revocationPending -> minOf(serverPollMs, REVOCATION_PENDING_POLL_CAP_MS)
        else -> serverPollMs
    }

    /**
     * True when a poll is due. [lastPollAtMs] and [nowMs] are on one monotonic clock
     * (`SystemClock.elapsedRealtime()`), so a wall-clock change can neither stall nor flood the poll.
     * [lastPollAtMs] null means this service has not polled yet: poll on the first tick.
     */
    fun pollDue(
        lastPollAtMs: Long?,
        nowMs: Long,
        serverPollMs: Long,
        interactive: Boolean,
        restricted: Boolean = false,
        revocationPending: Boolean = false,
    ): Boolean {
        if (lastPollAtMs == null) return true
        return nowMs - lastPollAtMs >= effectivePollMs(serverPollMs, interactive, restricted, revocationPending)
    }

    /**
     * How long the loop waits before it next asks [pollDue] (#673). A 10 s rule read by a 15 s tick is a
     * 15 s poll, so the tick follows the state: while restricted the loop wakes at the interval it is
     * going to use. An unrestricted phone keeps the 15 s tick and its idle cost.
     */
    fun pollTickMs(restricted: Boolean): Long = if (restricted) RESTRICTED_POLL_MS else POLL_TICK_MS

    /**
     * True when a `CommandPollWorker` run should fetch. The periodic 15-minute WorkManager job is a
     * backstop for when [LocationService] is not running; while it runs, the service's own poll
     * (paced by [pollDue]) covers commands, and a periodic worker fetch would undo the idle budget.
     * A run a push woke (`requestFetchNow`) always fetches, because that is how a lock reaches a
     * dozing phone.
     */
    fun workerShouldPoll(locationServiceRunning: Boolean, wake: Boolean): Boolean =
        wake || !locationServiceRunning

    /**
     * True when a `CommandPollWorker` run should fetch while either foreground host
     * ([LocationService] or [AccessibilityMonitorService] via [ForegroundCommandHost]) may be
     * polling on the server's cadence. A periodic run skips whenever either host is active;
     * a push-woken run ([wake]) always fetches; when neither host runs, the periodic backstop runs.
     */
    fun workerShouldPoll(
        locationServiceRunning: Boolean,
        foregroundHostRunning: Boolean,
        wake: Boolean,
    ): Boolean = wake || (!locationServiceRunning && !foregroundHostRunning)

    /** Live activity goes up while the screen is on, and once more on the tick after it turns off. */
    fun shouldPostLiveActivity(interactive: Boolean, wasInteractive: Boolean): Boolean =
        interactive || wasInteractive

    /**
     * When what waits is due, by its age alone; [shouldFlushWhileAwake] is what decides on an upload.
     *
     * @param bufferedSinceMs when the oldest ping still in memory was buffered, on the same monotonic
     *   clock as [nowMs] (`SystemClock.elapsedRealtime()`), or null when the memory buffer is empty.
     * @param hasStoredBatch a batch is waiting in Room after a failed upload.
     * @param lastUploadMs when this service last uploaded a ping, on the same clock, or null when it has
     *   not yet: the first position after a start goes up on the next tick.
     */
    fun shouldFlushPings(
        moving: Boolean,
        paused: Boolean,
        bufferedSinceMs: Long?,
        hasStoredBatch: Boolean,
        lastUploadMs: Long?,
        nowMs: Long,
    ): Boolean {
        if (paused) return true // nothing is sent then (ADR-0008 §3), what is in memory is stored (ADR-0094)
        if (hasStoredBatch) return true
        if (bufferedSinceMs == null) return false
        if (moving || lastUploadMs == null) return true
        if (nowMs - lastUploadMs >= STATIONARY_FLUSH_AGE_MS) return true
        return nowMs - bufferedSinceMs >= STATIONARY_FLUSH_AGE_MS
    }

    /**
     * #2335: when to decide on an upload is the 60 s tick, and also every moment when something else has the phone
     * awake: a position arrives, or a contact with the server ends. The tick stands still while the processor sleeps, so
     * those are the only chances of a phone that rests. This is the rule for all of them.
     *
     * @param lastTryMs when the last upload started, whether it worked or not, or null when none has.
     */
    fun shouldFlushWhileAwake(
        moving: Boolean,
        paused: Boolean,
        bufferedSinceMs: Long?,
        hasStoredBatch: Boolean,
        lastUploadMs: Long?,
        lastTryMs: Long?,
        nowMs: Long,
    ): Boolean {
        if (lastTryMs != null && nowMs - lastTryMs < MIN_UPLOAD_GAP_MS) return false
        return shouldFlushPings(moving, paused, bufferedSinceMs, hasStoredBatch, lastUploadMs, nowMs + EARLY_FLUSH_MS)
    }
}
