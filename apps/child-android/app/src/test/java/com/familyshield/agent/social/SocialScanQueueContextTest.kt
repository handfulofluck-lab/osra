package com.familyshield.agent.social

import android.content.Context
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.db.PendingScanDao
import com.familyshield.agent.data.db.PendingScanEntity
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SocialContextUploadDto
import com.familyshield.agent.network.dto.SocialContextUploadResultDto
import com.familyshield.agent.network.dto.SocialScanBatchDto
import com.familyshield.agent.network.dto.SocialScanBatchResultDto
import com.familyshield.agent.network.dto.SocialScanItemResultDto
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * Queue-level integration tests for #1305 item 7 / ADR-0053 (Codex #1305 7254047937):
 * - `ok` alone (without a concerning `contextReceipt`) NEVER triggers `postSocialContext`.
 * - A concerning `contextReceipt` matching `occurrenceId` uploads up to 3 before lines and
 *   subsequent lines up to 3 after lines via `POST /v1/social/context`, keeping scope keys local.
 * - `contextEnabled = false` (production default) never buffers or uploads context.
 */
class SocialScanQueueContextTest {

    private val scope = ConversationScope(
        pairingGeneration = "gen-test-1",
        appPackage = "com.whatsapp",
        verifiedChatKey = "verified-chat-1",
    )

    private fun staged(id: String, elapsed: Long, dir: Direction, text: String) = StagedChatLine(
        scope = scope,
        occurrenceId = id,
        observedAtElapsedMs = elapsed,
        direction = dir,
        redactedText = text,
    )

    // Mutant: treating ok=true as permission to upload context, omitting before/after, or uploading
    // when contextEnabled=false fails this test.
    @Test
    fun `uploads context only on concerning receipt and never on benign ok or disabled flag`() = runBlocking {
        val rows = CopyOnWriteArrayList<PendingScanEntity>()
        val dao = object : PendingScanDao {
            private var nextId = 1L
            override suspend fun insert(row: PendingScanEntity): Long {
                val id = nextId++
                rows += row.copy(id = id)
                return id
            }
            override suspend fun insertOccurrenceMarker(marker: com.familyshield.agent.data.db.SmsHarvestOccurrenceEntity): Long = 1L
            override suspend fun scanMarksBetween(from: String, until: String): List<String> =
                emptyList()
            override suspend fun pruneOccurrenceMarkers(stage: String, keep: Int, maxPrunableTs: Long) {}
            override suspend fun oldest(limit: Int): List<PendingScanEntity> =
                rows.sortedBy { it.createdAt }.take(limit)
            override suspend fun newestForScope(scope: String, notAfter: Long, limit: Int): List<PendingScanEntity> =
                rows.filter { it.scanScope == scope && it.createdAt <= notAfter }.sortedBy { it.createdAt }.takeLast(limit).reversed()
            override suspend fun oldestForScope(scope: String, limit: Int): List<PendingScanEntity> =
                rows.filter { it.scanScope == scope }.sortedBy { it.createdAt }.take(limit)
            override suspend fun delete(id: Long) {
                rows.removeIf { it.id == id }
            }
            override suspend fun bumpAttempts(id: Long) {}
            override suspend fun deleteOldestOfFullestChat(): Int = 0
            override suspend fun apps(): List<String> = emptyList()
            override suspend fun purge(olderThanMs: Long, maxAttempts: Int): Int = 0
            override suspend fun count(): Int = rows.size
            override suspend fun setEventId(id: Long, eventId: String) = Unit
            override suspend fun countForScope(scope: String): Int = rows.count { it.scanScope == scope }
            override suspend fun deleteOtherScopes(scope: String): Int { val n = rows.count { it.scanScope != scope }; rows.removeIf { it.scanScope != scope }; return n }
            override suspend fun deleteForAppUpTo(app: String, upTo: Long): Int = 0
            override suspend fun newestOf(app: String): Long? = null
            override suspend fun deleteForApp(app: String): Int { val n = rows.count { it.app == app }; rows.removeIf { it.app == app }; return n }
            override suspend fun deleteAll(): Int { val n = rows.size; rows.clear(); return n }
        }

        val contextUploads = CopyOnWriteArrayList<SocialContextUploadDto>()
        val scanBatchResults = ArrayDeque<List<SocialScanItemResultDto>>()
        val api = object : ApiService by Mockito.mock(ApiService::class.java) {
            override suspend fun postSocialScanBatch(batch: SocialScanBatchDto, planVersion: Int?): SocialScanBatchResultDto =
                SocialScanBatchResultDto(scanBatchResults.removeFirst())

            override suspend fun postSocialContext(body: SocialContextUploadDto, planVersion: Int?): SocialContextUploadResultDto {
                contextUploads += body
                return SocialContextUploadResultDto(ok = true, alertUpdated = true)
            }
        }
        val settings = Mockito.mock(AgentSettings::class.java)
        Mockito.`when`(settings.childId()).thenReturn("child-1")
        Mockito.`when`(settings.deviceId()).thenReturn("dev-1")
        val pairedDecision1 = com.familyshield.agent.setup.PairingDecision(
            state = com.familyshield.agent.setup.PairingLifecycleState.PAIRED,
            canSignAndUpload = true,
            managed = com.familyshield.agent.setup.ManagedDecision.MANAGED,
            mayCollect = true,
            scanScopeDecision = com.familyshield.agent.setup.ScanScopeDecision.Value("child-1:dev-1"),
            collectScope = "child-1:dev-1",
        )
        Mockito.`when`(settings.classifyPairingState(Mockito.any(), Mockito.any())).thenReturn(pairedDecision1)
        val rules = Mockito.mock(RuleRepository::class.java)
        val appContext = Mockito.mock(Context::class.java)

        val queue = SocialScanQueue(
            api,
            settings,
            rules,
            dao,
            appContext,
            Mockito.mock(com.familyshield.agent.data.ConsentState::class.java),
        )
        queue.elapsedClock = { 5_500L }
        queue.waitingClock = { 5_500L } // the lines below were read at 3 and 4 seconds on this clock

        // 1. Default OFF: zero uploads even when staged lines arrive.
        assertEquals(false, queue.contextEnabled)
        queue.stagedContextSink.onLine(staged("occ-off", 1_000L, Direction.INBOUND, "ignored while off"))
        assertEquals(0, queue.contextBuffer.trackedScopeCount)

        // 2. Enable staging context.
        queue.contextEnabled = true
        queue.stagedContextSink.onLine(staged("occ-1", 1_000L, Direction.INBOUND, "before 1"))
        queue.stagedContextSink.onLine(staged("occ-2", 2_000L, Direction.OUTBOUND, "before 2"))
        queue.stagedContextSink.onLine(staged("occ-benign", 3_000L, Direction.INBOUND, "hello friend"))
        queue.stagedContextSink.onLine(staged("occ-flag", 4_000L, Direction.INBOUND, "flagged message"))

        // Insert the newer row first to exercise the real DAO's createdAt ordering.
        queue.enqueue("whatsapp", "Peer", "flagged message", occurrenceId = "occ-flag", readAtMs = 4_000L)
        withTimeout(2_000) {
            while (rows.isEmpty()) yield()
        }
        queue.enqueue("whatsapp", "Peer", "hello friend", occurrenceId = "occ-benign", readAtMs = 3_000L)
        withTimeout(2_000) {
            while (rows.size < 2 || queue.contextBuffer.trackedOccurrenceCount < 4) yield()
        }

        // Benign gets ok=true without receipt; flagged gets ok=true, flagged=true, contextReceipt.
        scanBatchResults.addLast(
            listOf(
                SocialScanItemResultDto(ok = true, flagged = false, contextReceipt = null),
                SocialScanItemResultDto(ok = true, flagged = true, contextReceipt = "v1.receipt.xyz"),
            ),
        )
        queue.flush()

        assertEquals(1, contextUploads.size)
        val first = contextUploads[0]
        assertEquals("dev-1", first.deviceId)
        assertEquals("v1.receipt.xyz", first.receipt)
        assertEquals(listOf("before 1", "before 2", "hello friend"), first.before?.map { it.text })
        assertEquals(listOf("inbound", "outbound", "inbound"), first.before?.map { it.direction })
        assertTrue(first.after == null)

        // Subsequent line triggers incremental post-context upload.
        queue.stagedContextSink.onLine(staged("occ-after-1", 6_000L, Direction.OUTBOUND, "after 1"))
        withTimeout(2_000) {
            while (contextUploads.size < 2) yield()
        }
        assertEquals(listOf("after 1"), contextUploads[1].after?.map { it.text })
        assertEquals(listOf("outbound"), contextUploads[1].after?.map { it.direction })

        // Scope invalidation wipes the pending window immediately.
        queue.stagedContextSink.onScopeInvalidated(scope)
        withTimeout(2_000) {
            while (queue.contextBuffer.pendingWindowCount > 0) yield()
        }
        assertEquals(0, queue.contextBuffer.trackedScopeCount)
    }

    @Test
    fun `identical text at one timestamp keeps each row's occurrence identity`() = runBlocking {
        // Mutant: key pending occurrences by content and the first row resolves the second line's context.
        val rows = CopyOnWriteArrayList<PendingScanEntity>()
        val dao = object : PendingScanDao {
            private var nextId = 1L
            override suspend fun insert(row: PendingScanEntity): Long {
                val id = nextId++
                rows += row.copy(id = id)
                return id
            }
            override suspend fun insertOccurrenceMarker(marker: com.familyshield.agent.data.db.SmsHarvestOccurrenceEntity): Long = 1L
            override suspend fun scanMarksBetween(from: String, until: String): List<String> =
                emptyList()
            override suspend fun pruneOccurrenceMarkers(stage: String, keep: Int, maxPrunableTs: Long) {}
            override suspend fun oldest(limit: Int): List<PendingScanEntity> = rows.sortedBy { it.createdAt }.take(limit)
            override suspend fun newestForScope(scope: String, notAfter: Long, limit: Int): List<PendingScanEntity> =
                rows.filter { it.scanScope == scope && it.createdAt <= notAfter }.sortedBy { it.createdAt }.takeLast(limit).reversed()
            override suspend fun oldestForScope(scope: String, limit: Int): List<PendingScanEntity> = rows.filter { it.scanScope == scope }.sortedBy { it.createdAt }.take(limit)
            override suspend fun delete(id: Long) { rows.removeIf { it.id == id } }
            override suspend fun bumpAttempts(id: Long) {}
            override suspend fun deleteOldestOfFullestChat(): Int = 0
            override suspend fun apps(): List<String> = emptyList()
            override suspend fun purge(olderThanMs: Long, maxAttempts: Int): Int = 0
            override suspend fun count(): Int = rows.size
            override suspend fun setEventId(id: Long, eventId: String) = Unit
            override suspend fun countForScope(scope: String): Int = rows.count { it.scanScope == scope }
            override suspend fun deleteOtherScopes(scope: String): Int { val n = rows.count { it.scanScope != scope }; rows.removeIf { it.scanScope != scope }; return n }
            override suspend fun deleteForAppUpTo(app: String, upTo: Long): Int = 0
            override suspend fun newestOf(app: String): Long? = null
            override suspend fun deleteForApp(app: String): Int { val n = rows.count { it.app == app }; rows.removeIf { it.app == app }; return n }
            override suspend fun deleteAll(): Int { val n = rows.size; rows.clear(); return n }
        }
        val contextUploads = CopyOnWriteArrayList<SocialContextUploadDto>()
        val api = object : ApiService by Mockito.mock(ApiService::class.java) {
            override suspend fun postSocialScanBatch(batch: SocialScanBatchDto, planVersion: Int?): SocialScanBatchResultDto =
                SocialScanBatchResultDto(listOf(
                    SocialScanItemResultDto(ok = true, flagged = true, contextReceipt = "receipt-A"),
                    SocialScanItemResultDto(ok = true, flagged = false, contextReceipt = null),
                ))
            override suspend fun postSocialContext(body: SocialContextUploadDto, planVersion: Int?): SocialContextUploadResultDto {
                contextUploads += body
                return SocialContextUploadResultDto(ok = true, alertUpdated = true)
            }
        }
        val settings = Mockito.mock(AgentSettings::class.java)
        Mockito.`when`(settings.childId()).thenReturn("child-1")
        Mockito.`when`(settings.deviceId()).thenReturn("dev-1")
        val pairedDecision1 = com.familyshield.agent.setup.PairingDecision(
            state = com.familyshield.agent.setup.PairingLifecycleState.PAIRED,
            canSignAndUpload = true,
            managed = com.familyshield.agent.setup.ManagedDecision.MANAGED,
            mayCollect = true,
            scanScopeDecision = com.familyshield.agent.setup.ScanScopeDecision.Value("child-1:dev-1"),
            collectScope = "child-1:dev-1",
        )
        Mockito.`when`(settings.classifyPairingState(Mockito.any(), Mockito.any())).thenReturn(pairedDecision1)
        val queue = SocialScanQueue(api, settings, Mockito.mock(RuleRepository::class.java), dao, Mockito.mock(Context::class.java), Mockito.mock(com.familyshield.agent.data.ConsentState::class.java))
        queue.contextEnabled = true
        queue.elapsedClock = { 1_500L }
        queue.stagedContextSink.onLine(staged("occ-a", 1_000L, Direction.INBOUND, "first context"))
        queue.stagedContextSink.onLine(staged("occ-b", 1_000L, Direction.INBOUND, "second context"))
        queue.enqueue("whatsapp", "Peer", "repeat", nowMs = 1_000L, occurrenceId = "occ-a")
        withTimeout(2_000) {
            while (rows.isEmpty()) yield()
        }
        queue.enqueue("whatsapp", "Peer", "repeat", nowMs = 1_000L, occurrenceId = "occ-b")
        withTimeout(2_000) {
            while (rows.size < 2 || queue.contextBuffer.trackedOccurrenceCount < 2) yield()
        }

        queue.flush()

        assertEquals(null, contextUploads.single().before)
        assertEquals(listOf("second context"), contextUploads.single().after?.map { it.text })
    }

    private fun recorderQueue(
        api: ApiService = Mockito.mock(ApiService::class.java),
        dao: PendingScanDao = Mockito.mock(PendingScanDao::class.java),
        consent: com.familyshield.agent.data.ConsentState? = null,
    ): SocialScanQueue {
        val settings = Mockito.mock(AgentSettings::class.java)
        Mockito.`when`(settings.baseUrlSync()).thenReturn("https://api.staging.osratech.com")
        Mockito.`when`(settings.mayCollectSync(Mockito.anyBoolean(), Mockito.anyBoolean())).thenReturn(true)
        Mockito.`when`(settings.pairingGenerationSync()).thenReturn("gen-common")
        runBlocking {
            Mockito.`when`(settings.childId()).thenReturn("child-common")
            Mockito.`when`(settings.deviceId()).thenReturn("device-common")
            val pairedDecision = com.familyshield.agent.setup.PairingDecision(
                state = com.familyshield.agent.setup.PairingLifecycleState.PAIRED,
                canSignAndUpload = true,
                managed = com.familyshield.agent.setup.ManagedDecision.MANAGED,
                mayCollect = true,
                scanScopeDecision = com.familyshield.agent.setup.ScanScopeDecision.Value("child-common:device-common"),
                collectScope = "child-common:device-common",
            )
            Mockito.`when`(settings.classifyPairingState(Mockito.any(), Mockito.any())).thenReturn(pairedDecision)
        }
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled(Mockito.anyString())).thenReturn(true)
        return SocialScanQueue(
            api,
            settings,
            rules,
            dao,
            Mockito.mock(Context::class.java),
            consent ?: Mockito.mock(com.familyshield.agent.data.ConsentState::class.java),
        )
    }

    private fun realConsent(): com.familyshield.agent.data.ConsentState {
        val settings = Mockito.mock(AgentSettings::class.java)
        val context = Mockito.mock(Context::class.java)
        val prefs = Mockito.mock(android.content.SharedPreferences::class.java)
        Mockito.`when`(prefs.contains(Mockito.anyString())).thenReturn(false)
        Mockito.`when`(context.getSharedPreferences(Mockito.anyString(), Mockito.anyInt())).thenReturn(prefs)
        return com.familyshield.agent.data.ConsentState(settings, context)
    }

    @Test
    fun `common recorder covers all 14 app keys with unknown direction and scoped identities`() {
        // Mutant: leaving any app on the old verified-WhatsApp-only path leaves no receipt snapshot.
        val queue = recorderQueue()
        queue.contextEnabled = true
        for ((index, appKey) in MonitoredApps.APP_KEYS.withIndex()) {
            queue.recordContextLine(
                appKey = appKey,
                appPackage = "$appKey.package",
                sourceIdentity = "screen:Peer-$appKey",
                verifiedChatKey = null,
                direction = Direction.UNKNOWN,
                occurrenceId = "occ-$appKey",
                redactedText = "line $appKey",
                consentPaused = false,
                observedAtElapsedMs = 1_000L + index,
            )
        }

        assertEquals(14, queue.contextBuffer.trackedScopeCount)
        queue.recordContextLine(
            appKey = "whatsapp",
            appPackage = "whatsapp.package",
            sourceIdentity = "screen:Peer-whatsapp",
            verifiedChatKey = null,
            direction = Direction.UNKNOWN,
            occurrenceId = "occ-whatsapp-flagged",
            redactedText = "flagged whatsapp",
            consentPaused = false,
            observedAtElapsedMs = 1_500L,
        )
        val upload = queue.contextBuffer.onConcerningReceipt("occ-whatsapp-flagged", "receipt-whatsapp", 2_000L)
        assertEquals(listOf("line whatsapp"), upload?.before?.map { it.text })
        assertEquals(listOf(Direction.UNKNOWN), upload?.before?.map { it.direction })
    }

    @Test
    fun `common recorder keeps closed notification and SMS lines in their own source scopes`() {
        val queue = recorderQueue()
        queue.contextEnabled = true
        queue.recordContextLine(
            appKey = "whatsapp",
            appPackage = "com.whatsapp",
            sourceIdentity = "notification:key-1",
            verifiedChatKey = null,
            direction = Direction.UNKNOWN,
            occurrenceId = "notification-1",
            redactedText = "closed-chat line",
            consentPaused = false,
            observedAtElapsedMs = 1_000L,
        )
        queue.recordContextLine(
            appKey = "sms",
            appPackage = "sms",
            sourceIdentity = "sms:+15550000000",
            verifiedChatKey = null,
            direction = Direction.INBOUND,
            occurrenceId = "sms-1",
            redactedText = "SMS line",
            consentPaused = false,
            observedAtElapsedMs = 1_100L,
        )
        queue.recordContextLine(
            appKey = "whatsapp",
            appPackage = "com.whatsapp",
            sourceIdentity = "notification:key-1",
            verifiedChatKey = null,
            direction = Direction.UNKNOWN,
            occurrenceId = "notification-flagged",
            redactedText = "flagged notification",
            consentPaused = false,
            observedAtElapsedMs = 1_150L,
        )
        queue.recordContextLine(
            appKey = "sms",
            appPackage = "sms",
            sourceIdentity = "sms:+15550000000",
            verifiedChatKey = null,
            direction = Direction.INBOUND,
            occurrenceId = "sms-flagged",
            redactedText = "flagged SMS",
            consentPaused = false,
            observedAtElapsedMs = 1_160L,
        )

        val notification = queue.contextBuffer.onConcerningReceipt("notification-flagged", "receipt-notification", 1_200L)
        val sms = queue.contextBuffer.onConcerningReceipt("sms-flagged", "receipt-sms", 1_300L)
        assertEquals(listOf("closed-chat line"), notification?.before?.map { it.text })
        assertEquals(listOf(Direction.UNKNOWN), notification?.before?.map { it.direction })
        assertEquals(listOf("SMS line"), sms?.before?.map { it.text })
        assertEquals(listOf(Direction.INBOUND), sms?.before?.map { it.direction })
    }

    @Test
    fun `common recorder refuses disabled paused and unidentified context`() {
        val queue = recorderQueue()
        queue.contextEnabled = false
        queue.recordContextLine(
            appKey = "whatsapp",
            appPackage = "com.whatsapp",
            sourceIdentity = "notification:key-off",
            verifiedChatKey = null,
            direction = Direction.UNKNOWN,
            occurrenceId = "off",
            redactedText = "off",
            consentPaused = false,
        )
        queue.contextEnabled = true
        queue.recordContextLine(
            appKey = "whatsapp",
            appPackage = "com.whatsapp",
            sourceIdentity = "notification:key-paused",
            verifiedChatKey = null,
            direction = Direction.UNKNOWN,
            occurrenceId = "paused",
            redactedText = "paused",
            consentPaused = true,
        )
        queue.recordContextLine(
            appKey = "whatsapp",
            appPackage = "com.whatsapp",
            sourceIdentity = null,
            verifiedChatKey = null,
            direction = Direction.UNKNOWN,
            occurrenceId = "unidentified",
            redactedText = "no safe scope",
            consentPaused = false,
        )

        assertEquals(0, queue.contextBuffer.trackedScopeCount)
    }

    @Test
    fun `consent withdrawal clears common history and pending windows before regrant`() {
        // Mutant: listening only to pairing/rules leaves notification and SMS context alive across withdrawal.
        val consent = realConsent()
        val queue = recorderQueue(consent = consent)
        queue.contextEnabled = true
        queue.recordContextLine(
            appKey = "whatsapp",
            appPackage = "com.whatsapp",
            sourceIdentity = "notification:consent-key",
            verifiedChatKey = null,
            direction = Direction.UNKNOWN,
            occurrenceId = "consent-before",
            redactedText = "before",
            consentPaused = false,
            observedAtElapsedMs = 1_000L,
        )
        queue.recordContextLine(
            appKey = "whatsapp",
            appPackage = "com.whatsapp",
            sourceIdentity = "notification:consent-key",
            verifiedChatKey = null,
            direction = Direction.UNKNOWN,
            occurrenceId = "consent-flagged",
            redactedText = "flagged",
            consentPaused = false,
            observedAtElapsedMs = 1_100L,
        )
        assertEquals(1, queue.contextBuffer.onConcerningReceipt("consent-flagged", "consent-receipt", 1_200L)?.before?.size)
        assertEquals(1, queue.contextBuffer.pendingWindowCount)

        Mockito.mockStatic(android.util.Log::class.java).use { consent.onPollStatus(428) }

        assertEquals(0, queue.contextBuffer.trackedScopeCount)
        assertEquals(0, queue.contextBuffer.trackedOccurrenceCount)
        assertEquals(0, queue.contextBuffer.pendingWindowCount)

        Mockito.mockStatic(android.util.Log::class.java).use { consent.onPollStatus(200) }
        queue.recordContextLine(
            appKey = "whatsapp",
            appPackage = "com.whatsapp",
            sourceIdentity = "notification:consent-key",
            verifiedChatKey = null,
            direction = Direction.UNKNOWN,
            occurrenceId = "consent-after-regrant",
            redactedText = "new line",
            consentPaused = false,
            observedAtElapsedMs = 1_300L,
        )
        assertEquals(null, queue.contextBuffer.onConcerningReceipt("consent-flagged", "consent-receipt", 1_400L))
        assertEquals(0, queue.contextBuffer.pendingWindowCount)
    }

    @Test
    fun `SMS durable insert binds the flagged receipt to its context upload`() = runBlocking {
        // Mutant: discarding insertOnce's row ID means flush cannot resolve the SMS occurrence.
        val rows = CopyOnWriteArrayList<PendingScanEntity>()
        val dao = object : PendingScanDao {
            private var nextId = 1L
            override suspend fun insert(scan: PendingScanEntity): Long {
                val id = nextId++
                rows += scan.copy(id = id)
                return id
            }
            override suspend fun insertOccurrenceMarker(marker: com.familyshield.agent.data.db.SmsHarvestOccurrenceEntity): Long = 1L
            override suspend fun scanMarksBetween(from: String, until: String): List<String> =
                emptyList()
            override suspend fun pruneOccurrenceMarkers(stage: String, keep: Int, maxPrunableTs: Long) {}
            override suspend fun oldest(limit: Int): List<PendingScanEntity> = rows.sortedBy { it.createdAt }.take(limit)
            override suspend fun newestForScope(scope: String, notAfter: Long, limit: Int): List<PendingScanEntity> =
                rows.filter { it.scanScope == scope && it.createdAt <= notAfter }.sortedBy { it.createdAt }.takeLast(limit).reversed()
            override suspend fun oldestForScope(scope: String, limit: Int): List<PendingScanEntity> = rows.filter { it.scanScope == scope }.sortedBy { it.createdAt }.take(limit)
            override suspend fun delete(id: Long) { rows.removeIf { it.id == id } }
            override suspend fun bumpAttempts(id: Long) {}
            override suspend fun deleteOldestOfFullestChat(): Int = 0
            override suspend fun apps(): List<String> = emptyList()
            override suspend fun purge(olderThanMs: Long, maxAttempts: Int): Int = 0
            override suspend fun count(): Int = rows.size
            override suspend fun setEventId(id: Long, eventId: String) = Unit
            override suspend fun countForScope(scope: String): Int = rows.count { it.scanScope == scope }
            override suspend fun deleteOtherScopes(scope: String): Int { val n = rows.count { it.scanScope != scope }; rows.removeIf { it.scanScope != scope }; return n }
            override suspend fun deleteForAppUpTo(app: String, upTo: Long): Int = 0
            override suspend fun newestOf(app: String): Long? = null
            override suspend fun deleteForApp(app: String): Int { val n = rows.count { it.app == app }; rows.removeIf { it.app == app }; return n }
            override suspend fun deleteAll(): Int { val n = rows.size; rows.clear(); return n }
        }
        val contextUploads = CopyOnWriteArrayList<SocialContextUploadDto>()
        val api = object : ApiService by Mockito.mock(ApiService::class.java) {
            override suspend fun postSocialScanBatch(batch: SocialScanBatchDto, planVersion: Int?): SocialScanBatchResultDto =
                SocialScanBatchResultDto(listOf(
                    SocialScanItemResultDto(ok = true, flagged = true, contextReceipt = "sms-receipt"),
                ))
            override suspend fun postSocialContext(body: SocialContextUploadDto, planVersion: Int?): SocialContextUploadResultDto {
                contextUploads += body
                return SocialContextUploadResultDto(ok = true, alertUpdated = true)
            }
        }
        val queue = recorderQueue(api = api, dao = dao)
        queue.contextEnabled = true
        queue.elapsedClock = { 2_000L }
        queue.recordContextLine(
            appKey = "sms",
            appPackage = "sms",
            sourceIdentity = "sms:+15550000000",
            verifiedChatKey = null,
            direction = Direction.INBOUND,
            occurrenceId = "sms-before",
            redactedText = "SMS before",
            consentPaused = false,
            observedAtElapsedMs = 1_000L,
        )
        queue.recordContextLine(
            appKey = "sms",
            appPackage = "sms",
            sourceIdentity = "sms:+15550000000",
            verifiedChatKey = null,
            direction = Direction.INBOUND,
            occurrenceId = "sms-flagged",
            redactedText = "SMS flagged",
            consentPaused = false,
            observedAtElapsedMs = 1_100L,
        )
        assertTrue(queue.enqueueDurable(
            app = "sms",
            contact = "+15550000000",
            text = "SMS flagged",
            nowMs = 1_100L,
            source = ScanQueuePolicy.SOURCE_SMS,
            occurrenceId = "sms-flagged",
            contactUncertain = true,
        ))

        queue.flush()

        withTimeout(2_000) {
            while (contextUploads.isEmpty()) yield()
        }
        assertEquals(listOf("SMS before"), contextUploads.single().before?.map { it.text })
        assertEquals(listOf("inbound"), contextUploads.single().before?.map { it.direction })
    }

    @Test
    fun `common recorder failure never escapes to suppress a scan`() {
        // Mutant: removing the best-effort boundary propagates this failure before the adapter can enqueue.
        val settings = Mockito.mock(AgentSettings::class.java)
        Mockito.`when`(settings.baseUrlSync()).thenReturn("https://api.staging.osratech.com")
        Mockito.`when`(settings.mayCollectSync(Mockito.anyBoolean(), Mockito.anyBoolean())).thenReturn(true)
        Mockito.`when`(settings.pairingGenerationSync()).thenReturn("gen-common")
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled(Mockito.anyString())).thenThrow(IllegalStateException("rule read failed"))
        val queue = SocialScanQueue(
            Mockito.mock(ApiService::class.java),
            settings,
            rules,
            Mockito.mock(PendingScanDao::class.java),
            Mockito.mock(Context::class.java),
            Mockito.mock(com.familyshield.agent.data.ConsentState::class.java),
        )
        queue.contextEnabled = true

        try {
            queue.recordContextLine(
                appKey = "whatsapp",
                appPackage = "com.whatsapp",
                sourceIdentity = "notification:key-failure",
                verifiedChatKey = null,
                direction = Direction.UNKNOWN,
                occurrenceId = "failure",
                redactedText = "line",
                consentPaused = false,
            )
        } catch (error: Throwable) {
            throw AssertionError("context failure escaped into the source scan path", error)
        }
        assertEquals(0, queue.contextBuffer.trackedScopeCount)
    }
}
