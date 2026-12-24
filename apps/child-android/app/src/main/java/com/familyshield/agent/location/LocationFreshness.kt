package com.familyshield.agent.location

import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * One position as the rules below see it. [takenAtMs] is the moment the fix was **taken**, in
 * milliseconds since boot (`SystemClock.elapsedRealtime()`), so a changed wall clock can neither make
 * an old fix look new nor block new ones.
 */
data class FixPoint(
    val takenAtMs: Long,
    val lat: Double,
    val lng: Double,
    val accuracyM: Float,
    /** Null when the provider sent no speed, which is normal for a network fix. */
    val speedMps: Float? = null,
)

/**
 * #1867: a parent saw a position that was 32 minutes old while the phone's location service was
 * running. Play services may answer a regular update with a cached fix that keeps its old time, and
 * nothing on the phone asked for a newer one. Pure, so the boundaries are tested with a fake clock.
 */
object LocationFreshnessPolicy {

    /** One stationary interval (5 min) plus one service tick: a regular update that is merely late is not a gap. */
    const val STALE_AFTER_MS: Long = 6L * 60L * 1000L

    /** The oldest answer Play services may give when we ask for a fresh fix. */
    const val MAX_UPDATE_AGE_MS: Long = 60L * 1000L

    /** How long one request for a fresh fix may take. */
    const val FIX_BUDGET_MS: Long = 30L * 1000L

    /** Wait after the first request; it doubles after every failed one, up to [MAX_RETRY_MS]. */
    const val FIRST_RETRY_MS: Long = 5L * 60L * 1000L

    /** A phone with no reception at all costs at most two requests an hour. */
    const val MAX_RETRY_MS: Long = 30L * 60L * 1000L

    /**
     * When the fix was taken, in ms since boot. A provider that leaves the since-boot time empty is
     * read through its wall-clock time. Never later than [nowMs]: a fix "from the future" would
     * otherwise block every later one in [isNewer].
     */
    fun takenAtMs(fixElapsedNanos: Long, fixWallMs: Long, nowMs: Long, nowWallMs: Long): Long {
        val taken = if (fixElapsedNanos > 0L) fixElapsedNanos / 1_000_000L else nowMs - max(0L, nowWallMs - fixWallMs)
        return min(taken, nowMs)
    }

    /** False for the fix we already have, and for one older than it: neither tells the parent anything new. */
    fun isNewer(newestTakenAtMs: Long?, takenAtMs: Long): Boolean =
        newestTakenAtMs == null || takenAtMs > newestTakenAtMs

    /**
     * True when the service should ask for a fresh fix itself.
     *
     * @param newestTakenAtMs when the newest fix we have was taken, or null when there is none yet;
     *   the age then counts from [serviceStartedAtMs].
     * @param lastAskAtMs when the service last asked, or null when it never did.
     * @param failedAsks requests in a row that brought nothing newer.
     */
    fun refreshDue(
        newestTakenAtMs: Long?,
        serviceStartedAtMs: Long,
        lastAskAtMs: Long?,
        failedAsks: Int,
        nowMs: Long,
    ): Boolean {
        if (nowMs - (newestTakenAtMs ?: serviceStartedAtMs) < STALE_AFTER_MS) return false
        return lastAskAtMs == null || nowMs - lastAskAtMs >= retryAfterMs(failedAsks)
    }

    fun retryAfterMs(failedAsks: Int): Long {
        val doublings = (failedAsks - 1).coerceIn(0, 10)
        return min(FIRST_RETRY_MS shl doublings, MAX_RETRY_MS)
    }

    /** For the log: how exact a fix was, in steps, so a line never helps to find the place. */
    fun accuracyBucket(accuracyM: Float): String = when {
        accuracyM <= 0f -> "unknown"
        accuracyM <= 20f -> "<=20m"
        accuracyM <= 100f -> "<=100m"
        accuracyM <= 1000f -> "<=1km"
        else -> ">1km"
    }
}

/**
 * #1867: is the phone on the move? The old rule was "faster than 5 m/s", which is 18 km/h, so a
 * walking child counted as sitting still and was located every 5 minutes. A network fix often carries
 * no speed at all, so the distance between fixes counts too.
 *
 * Moving starts, and goes on, with either sign:
 *  - the fix says at least [WALKING_SPEED_MPS], or
 *  - it is further from the last anchor than [MIN_DISTANCE_M] **and** than both fixes' accuracy
 *    together, so the jitter of a phone on a table is not a walk.
 *
 * It ends after [HOLD_MS] without a sign. The hold is needed because at one fix every 30 s a walker
 * covers about 40 m, less than the accuracy of an ordinary fix: the anchor stays where the last sign
 * was, and the distance adds up until it counts.
 *
 * Not thread-safe; `LocationService` calls it under its ping lock.
 */
class MotionTracker {

    private var anchor: FixPoint? = null
    private var lastSignAtMs: Long = 0L

    var moving: Boolean = false
        private set

    /** Reads one new fix and returns whether the phone counts as moving now. */
    fun onFix(fix: FixPoint): Boolean {
        val from = anchor
        val fast = fix.speedMps != null && fix.speedMps >= WALKING_SPEED_MPS
        val away = from != null && distanceM(from, fix) > max(MIN_DISTANCE_M, (from.accuracyM + fix.accuracyM).toDouble())
        when {
            fast || away -> {
                moving = true
                lastSignAtMs = fix.takenAtMs
                anchor = fix
            }
            moving && fix.takenAtMs - lastSignAtMs < HOLD_MS -> Unit
            else -> {
                moving = false
                anchor = fix
            }
        }
        return moving
    }

    fun reset() {
        anchor = null
        moving = false
    }

    companion object {
        /** 3.6 km/h. A slow walk is about 1.1 to 1.4 m/s; a phone at rest reports close to zero. */
        const val WALKING_SPEED_MPS: Float = 1.0f

        const val MIN_DISTANCE_M: Double = 50.0

        const val HOLD_MS: Long = 3L * 60L * 1000L

        private const val EARTH_RADIUS_M = 6_371_000.0

        internal fun distanceM(a: FixPoint, b: FixPoint): Double {
            val dLat = Math.toRadians(b.lat - a.lat)
            val dLng = Math.toRadians(b.lng - a.lng)
            val h = sin(dLat / 2) * sin(dLat / 2) +
                cos(Math.toRadians(a.lat)) * cos(Math.toRadians(b.lat)) * sin(dLng / 2) * sin(dLng / 2)
            return 2 * EARTH_RADIUS_M * asin(min(1.0, sqrt(h)))
        }
    }
}
