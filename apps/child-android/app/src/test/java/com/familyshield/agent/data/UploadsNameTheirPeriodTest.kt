package com.familyshield.agent.data

import android.app.Application
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.SocialContextUploadDto
import com.familyshield.agent.network.dto.SocialContextUploadResultDto
import com.familyshield.agent.network.dto.SocialScanBatchDto
import com.familyshield.agent.network.dto.SocialScanBatchResultDto
import com.familyshield.agent.network.dto.SocialScanItemResultDto
import com.familyshield.agent.network.dto.SuggestiveSiteVisitDto
import com.familyshield.agent.social.ConversationScope
import com.familyshield.agent.social.Direction
import com.familyshield.agent.social.SocialScanQueue
import com.familyshield.agent.social.StagedChatLine
import com.familyshield.agent.vpn.SuggestiveSiteVisitReporter
import java.io.File
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** What goes out at once names the settings period it happened in, as the waiting rows do. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class UploadsNameTheirPeriodTest {
    private val context = RuntimeEnvironment.getApplication()
    private val phone = PairedPhone(context)
    private val visits = CopyOnWriteArrayList<SuggestiveSiteVisitDto>()
    private val contexts = CopyOnWriteArrayList<SocialContextUploadDto>()
    private val receipts = ArrayDeque<String?>()
    private val scanNumbers = CopyOnWriteArrayList<Int?>()
    private val contextNumbers = CopyOnWriteArrayList<Int?>()
    private var offline = false

    private val api = object : ApiService by Mockito.mock(ApiService::class.java) {
        override suspend fun postSuggestiveSiteVisit(deviceId: String, visit: SuggestiveSiteVisitDto) { visits += visit }
        override suspend fun postSocialScanBatch(batch: SocialScanBatchDto, planVersion: Int?): SocialScanBatchResultDto {
            if (offline) throw IOException("offline")
            scanNumbers += planVersion
            return SocialScanBatchResultDto(
                batch.items.map { receipts.removeFirst().let { r -> SocialScanItemResultDto(ok = true, flagged = r != null, contextReceipt = r) } },
            )
        }
        override suspend fun postSocialContext(body: SocialContextUploadDto, planVersion: Int?): SocialContextUploadResultDto {
            contextNumbers += planVersion
            contexts += body
            return SocialContextUploadResultDto(ok = true)
        }
    }

    private suspend fun waitFor(what: () -> Boolean) = withTimeout(5_000) { while (!what()) delay(5) }

    @Test
    fun `a page that waits for its turn keeps the period it was opened in`() = runBlocking {
        phone.pair("A")
        phone.settings.saveConsentPeriod("p1")
        val waiting = ArrayDeque<Runnable>()
        val later = object : CoroutineDispatcher() {
            override fun dispatch(context: CoroutineContext, block: Runnable) { waiting += block }
        }
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.suggestiveSiteAlertsEnabled()).thenReturn(true)
        SuggestiveSiteVisitReporter(api, phone.settings, rules, ConsentState(phone.settings, context), CoroutineScope(later))
            .observe("https://www.example.com/")
        phone.settings.saveConsentPeriod("p2")
        while (waiting.isNotEmpty()) waiting.removeFirst().run()
        assertEquals(listOf(SuggestiveSiteVisitDto("www.example.com", "p1")), visits)
    }

    @Test
    fun `the lines around a message never come from two periods`() = runBlocking {
        phone.pair("A")
        phone.settings.saveConsentPeriod("p1")
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled(Mockito.anyString())).thenReturn(true)
        val queue = SocialScanQueue(
            api, phone.settings, rules, phone.db.pendingScanDao(), context, ConsentState(phone.settings, context),
        )
        queue.retryScheduler = {}
        queue.reconnectWatcher = {}
        queue.contextEnabled = true
        queue.elapsedClock = { 5_000L }
        suspend fun flagged(id: String) {
            assertTrue(queue.enqueueDurable("whatsapp", "Peer", "text $id", occurrenceId = id))
            receipts += "receipt-$id"
            queue.flush()
        }
        queue.stagedContextSink.onLine(line("a", 1_000L))
        queue.stagedContextSink.onLine(line("b", 2_000L))
        flagged("b")
        phone.settings.saveConsentPeriod("p2")
        // It belongs to the new period, and must not follow the message of the one before.
        queue.stagedContextSink.onLine(line("c", 3_000L))
        queue.stagedContextSink.onLine(line("d", 4_000L))
        flagged("d")
        waitFor { contexts.size == 2 }
        assertEquals(listOf("p1", "p2"), contexts.map { it.consentPeriod })
        assertEquals(listOf(listOf("line a"), listOf("line c")), contexts.map { up -> up.before?.map { it.text } })
        assertTrue(contexts.all { it.after == null })
    }

    @Test
    fun `a message and the lines around it name the plan number the message was read with`() = runBlocking {
        phone.pair("A")
        phone.settings.hearPlan("running", 4)
        val rules = Mockito.mock(RuleRepository::class.java)
        Mockito.`when`(rules.socialMonitoringEnabled(Mockito.anyString())).thenReturn(true)
        val queue = SocialScanQueue(
            api, phone.settings, rules, phone.db.pendingScanDao(), context, ConsentState(phone.settings, context),
        )
        queue.retryScheduler = {}
        queue.reconnectWatcher = {}
        queue.contextEnabled = true
        queue.elapsedClock = { 5_000L }
        var clock = 1_000_000L
        queue.waitingClock = { clock }
        queue.stagedContextSink.onLine(line("a", 1_000L))
        queue.stagedContextSink.onLine(line("b", 2_000L))
        offline = true
        assertTrue(queue.enqueueDurable("whatsapp", "Peer", "text b", occurrenceId = "b"))
        queue.flush()
        phone.settings.hearPlan("paused", 5)
        phone.settings.hearPlan("running", 6)
        assertTrue(queue.enqueueDurable("whatsapp", "Peer", "text z", occurrenceId = "z"))
        offline = false
        clock += 60_000L // the wait after the failed try is over
        receipts += listOf("receipt", null)
        queue.flush()
        assertEquals(setOf(4, 6), scanNumbers.toSet())
        assertEquals(2, scanNumbers.size)
        waitFor { contexts.size == 1 }
        assertEquals("receipt", contexts.single().receipt)
        // Mutant: asking for the number when a later line goes out. It belongs to the same message.
        queue.stagedContextSink.onLine(line("c", 5_000L))
        waitFor { contexts.size == 2 }
        phone.settings.hearPlan("paused", 7)
        queue.stagedContextSink.onLine(line("d", 5_001L))
        waitFor { contexts.size == 3 }
        assertEquals(listOf<Int?>(4, 4, 4), contextNumbers)
    }

    private fun line(id: String, at: Long) = StagedChatLine(
        scope = ConversationScope("gen", "com.whatsapp", "chat"),
        occurrenceId = id,
        observedAtElapsedMs = at,
        direction = Direction.INBOUND,
        redactedText = "line $id",
    )

    /**
     * The other senders need a running service or screen. Their text shows that every alert about the child and every
     * activity event names a period, and that it is read before the work is handed over, not inside it.
     */
    @Test
    fun `every alert about the child and every activity event names a period read beforehand`() {
        val blocks = listOf("src/main", "src/full", "src/play").map(::File).filter(File::isDirectory)
            .flatMap { root -> root.walkTopDown().filter { it.extension == "kt" && it.parentFile.name != "dto" } }
            .flatMap { file -> constructorCalls(file.readText()).map { file.name to it } }
        val bound = blocks.filter { (_, call) -> !call.startsWith("AlertDto(") || BOUND.any { call.contains("category = \"$it\"") } }
        assertEquals("the senders this test knows", 16, bound.size)
        val nameless = bound.filterNot { (name, call) -> call.contains("consentPeriod =") || (name to call.lines().first()) in LATER }
        assertEquals(emptyList<Pair<String, String>>(), nameless)
        assertFalse(blocks.any { (_, call) -> call.contains("consentPeriodSync()") })
        val dated = blocks.filter { (_, call) -> call.contains("capturedAgoMs =") }.map { it.first }
        assertEquals(setOf("HelplineAlertWorker.kt", "InstallAlertDelivery.kt"), dated.toSet())
        // SOS and what the phone says about itself are never held back, so they carry no period.
        assertTrue(blocks.filter { it !in bound }.none { (_, call) -> call.contains("consentPeriod") })
    }

    private fun constructorCalls(text: String): List<String> =
        Regex("""(?<![A-Za-z])(AlertDto|ActivityEventDto)\(""").findAll(text).map { m ->
            var depth = 0
            val end = (m.range.last until text.length).first { i ->
                if (text[i] == '(') depth++ else if (text[i] == ')') depth--
                depth == 0
            }
            text.substring(m.range.first, end + 1)
        }.toList()

    private companion object {
        val BOUND = listOf("app_blocked", "web_threat", "install_request", "app_first_used", "unknown_contact", "helpline_visit")

        /** Its caller adds the period: UsageReporter.postLiveActivity. */
        val LATER = setOf("LiveActivity.kt" to "ActivityEventDto(type = \"app_usage\", payload = mapOf(\"app\" to app, \"minutes\" to minutes))")
    }
}
