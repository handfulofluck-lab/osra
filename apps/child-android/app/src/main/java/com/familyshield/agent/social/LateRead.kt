package com.familyshield.agent.social

/**
 * ADR-0096: the times of a message for the server, as "how long ago". The values of the waiting clock never leave the
 * phone, and a phone with a wrong date still says the right thing.
 */
internal object LateRead {
    /** The server compares a line with the messages of the 48 hours before it was read. */
    private const val LOOK_BACK_MS = 48L * 60 * 60 * 1000

    /**
     * [since] as the chat reader knows it, by the phone's date, moved onto the waiting clock. Null and 0 stay what they
     * are. A moment after the reading comes from a changed date: then nothing is known for sure, and the line notifies.
     */
    fun onWaitingClock(since: Long?, readAtDate: Long, readAt: Long): Long? = when {
        since == null || since == 0L -> since
        since > readAtDate -> null
        else -> readAt - (readAtDate - since)
    }

    fun ago(readAt: Long, now: Long): Long = (now - readAt).coerceAtLeast(0)

    /** Null, "no limit known" and a limit stay three different things. */
    fun within(maybeReadSince: Long?, readAt: Long, now: Long): Long? = when (maybeReadSince) {
        null -> null
        0L -> ago(readAt, now) + LOOK_BACK_MS
        else -> ago(maybeReadSince, now)
    }
}
