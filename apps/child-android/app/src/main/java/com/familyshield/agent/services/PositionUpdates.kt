package com.familyshield.agent.services

/**
 * The one running subscription to position updates of `LocationService` (#1867, #2166 review). It carries the period it
 * was asked for in, because it has no single moment of asking. The rules, all under one lock:
 *  - no request without a period: a pause ends the running one, and the next [check] after consent is back asks anew;
 *  - another period asks anew;
 *  - after [stop] nothing is asked for again, whoever calls. A position that was already on its way when the service
 *    ended would otherwise start a subscription that nothing ends until the process does.
 */
class PositionUpdates(
    private val period: () -> CollectionPeriod?,
    /** Asks Android and returns how to end it, or null when it could not be asked (no permission). */
    private val request: (askedIn: CollectionPeriod, intervalMs: Long) -> (() -> Unit)?,
    intervalMs: Long,
) {
    private class Running(val askedIn: CollectionPeriod, val end: () -> Unit)

    private var running: Running? = null
    private var stopped = false

    @Volatile
    var intervalMs: Long = intervalMs
        private set

    /** (Re)starts the updates with this interval. */
    @Synchronized
    fun start(intervalMs: Long = this.intervalMs) {
        this.intervalMs = intervalMs
        end()
        if (stopped) return
        val now = period() ?: return
        running = request(now, intervalMs)?.let { Running(now, it) }
    }

    /** Changes nothing while the running subscription belongs to the present period. */
    @Synchronized
    fun check() {
        if (running?.askedIn != period()) start()
    }

    @Synchronized
    fun stop() {
        stopped = true
        end()
    }

    private fun end() {
        running?.end?.invoke()
        running = null
    }
}
