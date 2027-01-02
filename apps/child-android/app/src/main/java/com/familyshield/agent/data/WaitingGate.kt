package com.familyshield.agent.data

/** ADR-0094's rules for what waits, in one place for every kind: how old it may get, and what a pause and an end mean. */
class WaitingGate(
    /** The [WaitingClock]. */
    val now: () -> Long,
    /** Nothing is collected or sent, and what waits stays. */
    val paused: () -> Boolean,
    /** Protection has ended for good: what waits is deleted. */
    val ended: () -> Boolean,
) {
    constructor(clock: WaitingClock, consent: ConsentState) : this(clock::now, consent::isPaused, consent::removalReleased)

    /** Read at this moment or before: too old. */
    fun tooOldAt(): Long = now() - WaitingData.MAX_AGE_MS

    /** A row without a time is as old as can be. */
    fun isYoung(readAt: Long?): Boolean = readAt != null && readAt > tooOldAt()

    /** Asked right before each request. */
    fun maySend(): Boolean = !paused() && !ended()
}
