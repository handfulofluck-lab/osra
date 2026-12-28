package com.familyshield.agent.services

import android.content.Context
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.db.FamilyShieldDatabase
import com.familyshield.agent.data.db.PendingPingDao
import com.familyshield.agent.data.db.PendingPingEntity
import com.familyshield.agent.location.FixPoint
import com.familyshield.agent.location.LocationFreshnessPolicy
import com.familyshield.agent.location.MotionTracker
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.LocationPingBatchDto
import com.familyshield.agent.network.dto.LocationPingDto
import dagger.hilt.android.qualifiers.ApplicationContext
import java.time.Instant
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Whose positions these are: one pairing, between two consent pauses. A position never leaves the phone in another
 * period than the one it was collected in, and what we remember about earlier positions ends with it.
 */
data class CollectionPeriod(val pairing: String?, val pauseEpoch: Long)

/** The name of the period that the rows in `pending_pings` belong to; null when nothing was noted yet. */
interface StoredPingOwner {
    var name: String?
}

/**
 * The positions that wait for an upload, in memory and in Room, and the only way they go up (#1867). `LocationService`
 * and `PendingPingWorker` share this one object, so both follow the same rules:
 *  - a position that is not newer than the last one is not queued;
 *  - when consent is paused, nothing more is sent and everything that waits is discarded (ADR-0008 §3), also in the
 *    middle of an upload and also when the pause was so short that nobody looked during it;
 *  - a new pairing starts with nothing remembered and nothing waiting.
 */
@Singleton
class PositionUploads internal constructor(
    private val period: () -> CollectionPeriod,
    /** Survives a restart, unlike [period]. Null while the phone is unpaired or its keys can't be read. */
    private val ownerName: () -> String?,
    private val paused: () -> Boolean,
    /** Wall clock; 0 when consent never came back after a pause. */
    private val resumedAtMs: () -> Long,
    private val dao: PendingPingDao,
    private val storedOwner: StoredPingOwner,
    private val post: suspend (LocationPingBatchDto) -> Unit,
    private val nowMs: () -> Long,
    private val nowWallMs: () -> Long,
    private val log: (String) -> Unit,
    /** Keeps the phone awake until the answer is called, or for [AWAKE_LIMIT_MS]. */
    private val keepAwake: () -> (() -> Unit) = { {} },
    private val awakeUploadMs: Long = AWAKE_UPLOAD_MS,
) {
    @Inject constructor(
        @ApplicationContext context: Context,
        settings: AgentSettings,
        consent: ConsentState,
        db: FamilyShieldDatabase,
        api: ApiService,
    ) : this(
        period = { CollectionPeriod(settings.pairingGenerationSync(), consent.pauseEpoch()) },
        ownerName = { settings.enrollmentKeySync()?.let { "$it/${consent.pauseEpoch()}" } },
        paused = consent::isPaused,
        resumedAtMs = consent::resumedAtMs,
        dao = db.pendingPingDao(),
        storedOwner = PreferencesOwner(context),
        post = { api.postLocationPings(it) },
        nowMs = SystemClock::elapsedRealtime,
        nowWallMs = System::currentTimeMillis,
        log = { Log.i(TAG, it) },
        keepAwake = { wakeLock(context) },
    )

    enum class Outcome {
        /** Everything that waited is on the server. */
        UPLOADED,

        /** Nothing waited. */
        NOTHING,

        /** The period ended (a pause or another pairing): what waited is gone. */
        DISCARDED,

        /** What did not arrive is kept for the next try. */
        FAILED,
    }

    data class Added(val queued: Boolean, val moving: Boolean)

    /** What we remember about one period; replaced as a whole when the period changes. Guarded by [lock]. */
    private class Memory(val period: CollectionPeriod) {
        val pings = ArrayList<LocationPingDto>()
        val motion = MotionTracker()

        /** #353: when the oldest ping now in [pings] was buffered. */
        var bufferedSinceMs: Long? = null

        /** When the newest fix we queued was taken (ms since boot), and its ping. */
        var newestTakenMs: Long? = null
        var newestPing: LocationPingDto? = null

        /** A position at least this new is on the server. */
        var uploadedThroughMs: Long? = null
        var lastUploadMs: Long? = null

        /** When the last upload started, whether it worked or not. */
        var lastTryMs: Long? = null
    }

    private val lock = Any()
    private var memory = Memory(period())

    /** Without it two uploads could send the same rows twice, or delete rows that were just saved. */
    private val flushMutex = Mutex()

    private inline fun <T> withMemory(block: (Memory) -> T): T = synchronized(lock) {
        val now = period()
        if (paused() || memory.period != now) memory = Memory(now)
        block(memory)
    }

    /**
     * The period to note right before asking Android for a position; [add] wants it back with the answer. Null while
     * paused: nothing may be asked for then, and an answer to such a request is refused.
     */
    fun periodForRequest(): CollectionPeriod? = withMemory { memory -> memory.period.takeUnless { paused() } }

    /**
     * Queues one position unless collection is paused, it was asked for in another period ([askedIn]), it was taken
     * before consent came back, or we already have one at least as new: one cached fix used to be sent up to ten times.
     */
    fun add(askedIn: CollectionPeriod?, fix: FixPoint, ping: LocationPingDto): Added = withMemory { memory ->
        val refused = paused() || askedIn != memory.period || takenBeforeResume(fix.takenAtMs) ||
            !LocationFreshnessPolicy.isNewer(memory.newestTakenMs, fix.takenAtMs)
        if (refused) return@withMemory Added(queued = false, moving = memory.motion.moving)
        memory.newestTakenMs = fix.takenAtMs
        memory.newestPing = ping
        if (memory.pings.isEmpty()) memory.bufferedSinceMs = nowMs()
        memory.pings.add(ping)
        Added(queued = true, moving = memory.motion.onFix(fix))
    }

    /** Compares ages, not clock times, so a phone whose clock was set back keeps sending positions. */
    private fun takenBeforeResume(takenAtMs: Long): Boolean {
        val resumedAgoMs = nowWallMs() - resumedAtMs()
        return resumedAgoMs >= 0L && nowMs() - takenAtMs > resumedAgoMs
    }

    fun newestTakenMs(): Long? = withMemory { it.newestTakenMs }

    fun bufferedSinceMs(): Long? = withMemory { it.bufferedSinceMs }

    fun lastUploadMs(): Long? = withMemory { it.lastUploadMs }

    /** True when the server has this position, or a newer one, from this pairing. */
    fun isOnServer(takenAtMs: Long): Boolean = withMemory { memory -> memory.uploadedThroughMs?.let { takenAtMs <= it } == true }

    suspend fun hasStored(): Boolean = dao.all().isNotEmpty()

    /** Uploads everything that waits, newest first, in parts the server accepts ([PingUpload]). */
    suspend fun flush(): Outcome = flushMutex.withLock { flushLocked() }

    /**
     * #2335: for the moments when something else has the phone awake. Uploads when [IdleCadence.shouldFlushWhileAwake]
     * says so and no upload is running, else returns null. The decision is made under [flushMutex], so two causes at
     * once send once, also when the upload fails.
     *
     * The phone stays awake for it, because what woke it lets go within moments. The upload gets [awakeUploadMs], so it
     * ends while the phone is still awake: one that stood still in the middle would keep every later one out. What did
     * not arrive is kept. When another upload is running, it gets that time to finish. A caller with less time says so
     * in [limitMs]: cut off from outside, an upload would not save what is left.
     */
    suspend fun flushIfDue(limitMs: Long = awakeUploadMs): Outcome? = awake {
        if (!flushMutex.tryLock()) {
            withTimeoutOrNull(limitMs) { flushMutex.withLock { } }
            return@awake null
        }
        try {
            val stored = hasStored()
            val due = withMemory {
                IdleCadence.shouldFlushWhileAwake(
                    moving = it.motion.moving,
                    paused = paused(),
                    bufferedSinceMs = it.bufferedSinceMs,
                    hasStoredBatch = stored,
                    lastUploadMs = it.lastUploadMs,
                    lastTryMs = it.lastTryMs,
                    nowMs = nowMs(),
                )
            }
            if (due) flushLocked(limitMs) else null
        } finally {
            flushMutex.unlock()
        }
    }

    /** Runs [block] with the phone awake and lets go in every case. For callers that start a coroutine: [stayAwake]. */
    private inline fun <T> awake(block: () -> T): T {
        val letGo = stayAwake()
        try {
            return block()
        } finally {
            letGo()
        }
    }

    /** To be called before the callback that woke the phone returns; the answer lets go. An upload never fails over it. */
    fun stayAwake(): () -> Unit = runCatching { keepAwake() }.getOrDefault {}

    private class TookTooLong : Exception()

    private suspend fun flushLocked(limitMs: Long = Long.MAX_VALUE): Outcome {
        val started = period()
        if (paused()) return discard()
        val owner = ownerName() ?: return Outcome.FAILED // not paired, or the keys can't be read right now
        val stored = storedFor(owner).map(PingUpload::fromStore)
        // After a restart of the app Android may give the last position again, while the one before is still stored.
        val storedPings = stored.map { it.ping }.toSet()
        withMemory { memory -> memory.pings.removeAll { it in storedPings } }
        val waiting = withMemory { ArrayList(it.pings) }
        val unsent = ArrayList(waiting)
        val all = waiting.map(PingUpload::fromMemory) + stored
        if (all.isEmpty()) return Outcome.NOTHING
        withMemory { it.lastTryMs = nowMs() }
        return try {
            withTimeoutOrNull(limitMs) {
                PingUpload.send(
                    items = all,
                    mayGoOn = { isStill(started) },
                    post = post,
                    onSent = { part ->
                        // Whole or not at all: what has arrived must not be sent again because the time ran out here.
                        withContext(NonCancellable) {
                            val fromMemory = part.filter { it.storedId == null }.map { it.ping }
                            unsent.removeAll(fromMemory)
                            noteSent(started, part.map { it.ping }, fromMemory)
                            dao.deleteByIds(part.mapNotNull { it.storedId })
                        }
                    },
                    nowWallMs = nowWallMs,
                    log = log,
                )
            } ?: run {
                log("upload: stopped after ${limitMs / 1000L} s, the rest is kept")
                throw TookTooLong()
            }
            if (isStill(started)) Outcome.UPLOADED else discard()
        } catch (e: CancellationException) {
            throw e // NOTE: never swallow coroutine cancellation
        } catch (e: Exception) {
            if (!isStill(started)) return discard()
            storedOwner.name = owner // before the rows: a pause from here on makes them someone else's
            dao.insertAll(
                unsent.map {
                    PendingPingEntity(lat = it.lat, lng = it.lng, accuracyM = it.accuracyM, timestamp = Instant.parse(it.timestamp).toEpochMilli())
                },
            )
            withMemory { it.drop(unsent) }
            Outcome.FAILED
        }
    }

    /** The flag as well as the counter: a withdrawal sets the flag first ([ConsentState]). */
    private fun isStill(started: CollectionPeriod): Boolean = !paused() && period() == started

    private suspend fun discard(): Outcome {
        withMemory { } // forgets what belongs to a period that is over
        // When this fails, the rows still carry the name of their old period and go at the next upload.
        runCatching { dao.clear() }.onFailure { if (it is CancellationException) throw it }
        return Outcome.DISCARDED
    }

    /**
     * Only rows with the name of this period are sent; all others are deleted first, and when that fails nothing is
     * sent. Rows without a name come from test builds older than this file: nobody can say whose they are. Every row
     * saved since has a name, so this never deletes what a family's phone saved while it was offline.
     */
    private suspend fun storedFor(owner: String): List<PendingPingEntity> {
        val saved = storedOwner.name
        if (saved != owner) {
            dao.clear()
            storedOwner.name = owner
        }
        return dao.all()
    }

    private fun noteSent(started: CollectionPeriod, sent: List<LocationPingDto>, fromMemory: List<LocationPingDto>) = withMemory { memory ->
        if (memory.period != started) return@withMemory
        memory.lastUploadMs = nowMs()
        memory.drop(fromMemory)
        // The newest is in the first part, so an old part that keeps failing can't hold back the answer to "Locate now".
        if (memory.newestPing in sent) memory.uploadedThroughMs = memory.newestTakenMs
    }

    /** A ping that arrived during the upload stays, and its batch age restarts now. */
    private fun Memory.drop(sent: List<LocationPingDto>) {
        pings.removeAll(sent)
        bufferedSinceMs = if (pings.isEmpty()) null else nowMs()
    }

    private class PreferencesOwner(context: Context) : StoredPingOwner {
        private val preferences by lazy { context.getSharedPreferences("position_uploads", Context.MODE_PRIVATE) }
        override var name: String?
            get() = preferences.getString("owner", null)
            set(value) {
                // commit, because the rows are written right after it.
                check(preferences.edit().putString("owner", value).commit()) { "owner of the stored positions not saved" }
            }
    }

    companion object {
        /** #2335: the longest time one upload may keep the phone awake (Ahmed's limit). Android ends it by itself. */
        const val AWAKE_LIMIT_MS: Long = 10_000L

        /** One second less, so that what did not arrive is saved before the phone sleeps. */
        const val AWAKE_UPLOAD_MS: Long = 9_000L

        private fun wakeLock(context: Context): () -> Unit {
            val lock = context.getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "osra:position-upload")
            lock.setReferenceCounted(false) // letting go after Android already did is no error
            lock.acquire(AWAKE_LIMIT_MS)
            return { lock.release() }
        }

        /**
         * #2335: the end of a contact with the server outside the service, for a push and for the worker behind it.
         * Never throws: a failed upload must not make a good contact look failed.
         */
        suspend fun afterContact(positions: PositionUploads, limitMs: Long = AWAKE_UPLOAD_MS, recordUpload: suspend () -> Unit) {
            try {
                if (positions.flushIfDue(limitMs) == Outcome.UPLOADED) recordUpload()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.w(TAG, "upload after a contact failed error=${e.javaClass.simpleName}")
            }
        }

        /** The same tag as the service, so one filter shows every upload. */
        private const val TAG = "LocationService"
    }
}
