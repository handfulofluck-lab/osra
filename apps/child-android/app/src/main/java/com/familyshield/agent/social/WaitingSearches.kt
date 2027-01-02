package com.familyshield.agent.social

import android.content.Context
import android.util.Log
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WaitingClock
import com.familyshield.agent.data.WaitingData
import com.familyshield.agent.data.WaitingGate
import com.familyshield.agent.data.db.PendingSearchDao
import com.familyshield.agent.data.db.PendingSearchEntity
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SearchEventDto
import com.familyshield.agent.setup.ScanScopeDecision
import dagger.hilt.android.qualifiers.ApplicationContext
import java.util.UUID
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import retrofit2.HttpException

/**
 * ADR-0094: a search is stored first and sent from there, so one made without internet waits instead of being lost. The
 * rules are the same as for messages: seven days, at most [WaitingData.MAX_SEARCHES], a pause keeps, a final end, a new
 * pairing or the parent's switch deletes. The text is redacted by [SearchQueryPolicy] before it gets here.
 */
@Singleton
class WaitingSearches internal constructor(
    private val dao: PendingSearchDao,
    private val api: ApiService,
    private val settings: AgentSettings,
    private val rules: RuleRepository,
    private val consent: ConsentState,
    private val gate: WaitingGate,
    ioDispatcher: CoroutineDispatcher,
    private val retryLater: () -> Unit,
    private val watchForReconnect: (onReconnect: () -> Unit) -> Unit,
    private val switchOffMarks: SwitchOffMarks,
) {
    @Inject constructor(
        @ApplicationContext context: Context,
        dao: PendingSearchDao,
        api: ApiService,
        settings: AgentSettings,
        rules: RuleRepository,
        consent: ConsentState,
        switchOffMarks: SwitchOffMarks,
    ) : this(
        dao, api, settings, rules, consent, WaitingGate(WaitingClock.get(context), consent), Dispatchers.IO,
        { ScanFlushWorker.scheduleRetry(context) }, ScanReconnect(context)::watch, switchOffMarks,
    )

    /** Tests wait for its jobs. */
    internal val scope = CoroutineScope(SupervisorJob() + ioDispatcher)
    private val mutex = Mutex()
    private var droppedForRoom = 0

    init {
        scope.launch { runCatching { dao.engines().forEach { engine -> dao.newestOf(engine)?.let { switchOffMarks.stored(marksOf(engine), it) } } } }
        consent.addListener { paused -> if (!paused) scope.launch { flush() } }
        rules.addRulesAppliedListener {
            if (!consent.isPaused()) scope.launch { flush() }
        }
    }

    /** [pauseEpoch] is the one at the moment of reading: a pause since then, even one that is over, drops the search. */
    fun add(engine: String, query: String, pauseEpoch: Long) {
        val owner = settings.ownerForNewRowSync()
        if (owner == null) {
            Log.w(TAG, SearchCaptureDiagPolicy.formatSkipped("upload", SearchCaptureDiagPolicy.SkipReason.MISSING_IDS))
            return
        }
        val search = PendingSearchEntity(
            engine = engine, query = query, readAt = switchOffMarks.readMoment(marksOf(engine), gate.now()), scanScope = owner.scope,
            consentPeriod = owner.consentPeriod, planVersion = owner.planVersion, eventId = UUID.randomUUID().toString(),
        )
        scope.launch {
            // Not behind [mutex]: a long sending must not keep a new search in memory.
            if (gate.ended() || consent.pauseEpoch() != pauseEpoch || consent.isPaused() || !isOn(engine)) return@launch
            val dropped = runCatching { dao.insertAndMakeRoom(search, WaitingData.MAX_SEARCHES) }.getOrElse {
                if (it is CancellationException) throw it
                Log.w(TAG, SearchCaptureDiagPolicy.formatUploadFailed(engine, errorType = it.javaClass.simpleName))
                return@launch
            }
            // Looked at after the storing: an "off" that comes later than this finds the row by itself.
            if (switchOffMarks.isBeforeOff(marksOf(engine), search.readAt)) {
                runCatching { dao.deleteForEnginesUpTo(listOf(engine), search.readAt) }
            }
            // The same for a final end, a removal or a new pairing.
            runCatching {
                if (gate.ended() || settings.deviceIdSync() == null) dao.clear() else settings.ownerForNewRowSync()?.let { dao.deleteOtherScopes(it.scope) }
            }
            if (dropped > 0) {
                droppedForRoom += dropped
                Log.w(TAG, SearchCaptureDiagPolicy.formatDroppedForRoom(droppedForRoom))
            }
            flush()
        }
    }

    suspend fun pendingCount(): Int = dao.count()

    /** Sends what waits, see [SendingOrder]. */
    suspend fun flush(): Unit = mutex.withLock {
        try {
            if (gate.ended()) return@withLock dao.clear()
            dao.deleteReadUpTo(gate.tooOldAt())
            // After a start the stored rules may bring a mark along, see [SwitchOffMarks].
            if (rules.storedRulesUnreadable()) return@withLock retryLater()
            deleteSwitchedOff()
            if (gate.paused() || !settings.isSignAndUploadAllowed()) return@withLock
            val pairing = (settings.resolveScanScopeDecision() as? ScanScopeDecision.Value)?.scope ?: return@withLock
            dao.deleteOtherScopes(pairing)
            if (!sendAll(pairing)) {
                retryLater()
                watchForReconnect { scope.launch { flush() } }
            }
        } catch (e: CancellationException) {
            throw e // NOTE: never swallow coroutine cancellation
        } catch (e: Exception) {
            Log.w(TAG, SearchCaptureDiagPolicy.formatUploadFailed("all", errorType = e.javaClass.simpleName))
            retryLater()
        }
    }

    /** Returns false when a search is left that a later try may get through. */
    private suspend fun sendAll(pairing: String): Boolean {
        val order = SendingOrder()
        var faultsInARow = 0
        var allDone = true
        while (true) {
            val next = order.next() ?: return allDone
            if (!gate.maySend() || settings.ownerForNewRowSync()?.scope != pairing) return true
            // Its time ran out during the request before, or its switch is or was off: it stays off the wire and goes later.
            if (!gate.isYoung(next.readAt) || !isOn(next.engine) || switchOffMarks.isBeforeOff(marksOf(next.engine), next.readAt)) continue
            when (send(next)) {
                Answer.SETTLED -> {
                    dao.delete(next.id)
                    faultsInARow = 0
                }
                Answer.FAULT -> {
                    allDone = false
                    if (++faultsInARow >= GIVE_UP_AFTER) return false
                }
                Answer.STOP -> return false
            }
        }
    }

    /** Each search once: a new one before the rest, so it doesn't wait behind days of old ones, and the rest oldest first. */
    private inner class SendingOrder {
        private val given = HashSet<Long>()
        private var newestGiven = 0L
        private var passed = 0L

        suspend fun next(): PendingSearchEntity? {
            val newest = dao.newest() ?: return null
            if (newest.id > newestGiven) {
                newestGiven = newest.id
                return newest.also { given += it.id }
            }
            while (true) {
                val oldest = dao.nextAfter(passed) ?: return null
                passed = oldest.id
                if (given.add(oldest.id)) return oldest
            }
        }
    }

    /** [FAULT]: perhaps because of this one search, so the next one gets its chance. [STOP]: no other would get through. */
    private enum class Answer { SETTLED, FAULT, STOP }

    private suspend fun send(search: PendingSearchEntity): Answer {
        val childId = settings.childId() ?: return Answer.STOP
        val deviceId = settings.deviceId() ?: return Answer.STOP
        val engine = search.engine
        val code = try {
            val response = api.postSearchEvent(
                SearchEventDto(
                    childId, deviceId, engine, search.query, search.consentPeriod, search.eventId,
                    capturedAgoMs = (gate.now() - search.readAt).coerceAtLeast(0),
                ),
                search.planVersion,
            )
            if (response.isSuccessful) {
                val body = runCatching { response.body()?.use { it.string() } }.getOrNull()
                val disposition = SearchCaptureDiagPolicy.classifyUploadDisposition(response.code(), body)
                Log.i(TAG, SearchCaptureDiagPolicy.formatUploaded(engine, response.code(), disposition))
                return Answer.SETTLED
            }
            runCatching { response.errorBody()?.close() }
            response.code()
        } catch (e: CancellationException) {
            throw e
        } catch (e: HttpException) {
            e.code()
        } catch (e: Exception) {
            Log.w(TAG, SearchCaptureDiagPolicy.formatUploadFailed(engine, errorType = e.javaClass.simpleName))
            return Answer.STOP
        }
        // Signing in, a pause (428) and a busy server say nothing about the search. Any other 4xx is the last word.
        if (code in 400..499 && code !in setOf(401, 408, 428, 429)) {
            Log.w(TAG, SearchCaptureDiagPolicy.formatUploadRefused(engine, code))
            return Answer.SETTLED
        }
        Log.w(TAG, SearchCaptureDiagPolicy.formatUploadFailed(engine, httpCode = code))
        return if (code >= 500) Answer.FAULT else Answer.STOP
    }

    private suspend fun deleteSwitchedOff() {
        val due = switchOffMarks.searchesToDelete()
        if (due.isEmpty()) return
        val waiting = dao.engines().groupBy(::marksOf)
        due.forEach { (kind, upTo) -> waiting[kind]?.let { dao.deleteForEnginesUpTo(it, upTo) } }
        switchOffMarks.deleted(due)
    }

    private fun marksOf(engine: String) = SwitchOffMarks.searchesOf(switchKey(engine))

    private fun isOn(engine: String) = rules.socialMonitoringEnabled(switchKey(engine))

    internal companion object {
        private const val TAG = "SearchCapture"
        private const val GIVE_UP_AFTER = 3

        /** The parent's switch that governs searches of [engine]. */
        fun switchKey(engine: String): String = when (engine) {
            "youtube" -> "youtube"
            AppSearchPolicy.IN_APP_ENGINE -> RuleRepository.IN_APP_SEARCH_KEY
            else -> "web_search"
        }
    }
}
