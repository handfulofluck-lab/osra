package com.familyshield.agent.social

import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RowOwner
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.WaitingGate
import com.familyshield.agent.data.db.PendingSearchDao
import com.familyshield.agent.data.db.PendingSearchEntity
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.setup.ScanScopeDecision
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.mockito.Mockito

/** For tests that read a screen and look at what is sent. The table itself: [WaitingSearchesTest]. */
internal fun searchesOn(
    api: ApiService,
    settings: AgentSettings,
    rules: RuleRepository,
    consent: ConsentState,
    period: () -> String? = { null },
    retryLater: () -> Unit = {},
): WaitingSearches {
    Mockito.doAnswer { RowOwner("child-1:device-1", period()) }.`when`(settings).ownerForNewRowSync()
    Mockito.doReturn("device-1").`when`(settings).deviceIdSync()
    runBlocking { Mockito.doReturn(ScanScopeDecision.Value("child-1:device-1")).`when`(settings).resolveScanScopeDecision() }
    return WaitingSearches(
        SearchesInMemory(), api, settings, rules, consent, WaitingGate({ 1_000L }, consent::isPaused, consent::removalReleased),
        Dispatchers.Unconfined, retryLater, {}, SwitchOffMarks(null) { 1_000L },
    )
}

private class SearchesInMemory : PendingSearchDao {
    private val rows = java.util.concurrent.CopyOnWriteArrayList<PendingSearchEntity>()
    private val ids = java.util.concurrent.atomic.AtomicLong()

    override suspend fun insert(search: PendingSearchEntity): Long = ids.incrementAndGet().also { rows += search.copy(id = it) }
    override suspend fun count(): Int = rows.size
    override suspend fun deleteOldest(n: Int) = repeat(n) { rows.removeAt(0) }
    override suspend fun newest(): PendingSearchEntity? = rows.lastOrNull()
    override suspend fun nextAfter(id: Long): PendingSearchEntity? = rows.firstOrNull { it.id > id }
    override suspend fun engines(): List<String> = rows.map { it.engine }.distinct()
    override suspend fun delete(id: Long) { rows.removeIf { it.id == id } }
    override suspend fun deleteForEnginesUpTo(engines: List<String>, upTo: Long) { rows.removeIf { it.engine in engines && it.readAt <= upTo } }
    override suspend fun newestOf(engine: String): Long? = rows.filter { it.engine == engine }.maxOfOrNull { it.readAt }
    override suspend fun deleteReadUpTo(readAt: Long) { rows.removeIf { it.readAt <= readAt } }
    override suspend fun deleteOtherScopes(scope: String) { rows.removeIf { it.scanScope != scope } }
    override suspend fun clear() = rows.clear()
}
