package com.familyshield.agent.setup

import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.BlocklistStore
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.RuleRepository.Decision
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.network.ApiService
import com.squareup.moshi.Moshi
import com.squareup.moshi.kotlin.reflect.KotlinJsonAdapterFactory
import java.io.File
import java.time.LocalTime
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * #1374: location updates and Chat Check wait until the child's notice was displayed. Lock, app blocking, time limits
 * and SOS, with its location, never do. On the emulator the lock, block, bedtime and SOS suites run with the notice
 * not displayed.
 *
 * Mutants:
 * - Drop the wait from `socialMonitoringEnabled` -> [Chat Check waits for the notice] fails.
 * - Ask `childNoticeWaiting` in `verdict` -> [blocking and time limits do not wait] fails.
 * - Drop it from `requestUpdates` or `askForFreshFixIfStale` -> [only location and Chat Check ask] fails.
 * - Ask it in any lock, SOS or blocking file, or in `locateNowOnce` -> [only location and Chat Check ask] fails.
 */
class ChildNoticeHoldTest {
    private val moshi: Moshi = Moshi.Builder().addLast(KotlinJsonAdapterFactory()).build()

    private fun repository(waiting: Boolean, rulesJson: String): RuleRepository {
        val settings = Mockito.mock(AgentSettings::class.java)
        runBlocking { Mockito.`when`(settings.rulesJson()).thenReturn(rulesJson) }
        Mockito.`when`(settings.isManagedWhenAlreadyActiveSync()).thenReturn(true)
        Mockito.`when`(settings.childNoticeWaiting()).thenReturn(waiting)
        return RuleRepository(
            api = Mockito.mock(ApiService::class.java),
            settings = settings,
            moshi = moshi,
            blocklist = Mockito.mock(BlocklistStore::class.java),
            usageDao = null,
            consent = Mockito.mock(ConsentState::class.java),
            packageFacts = Mockito.mock(PackageFacts::class.java),
        )
    }

    @Test
    fun `Chat Check waits for the notice`() = runBlocking {
        for (rules in listOf("{}", """{"socialMonitoring":{"whatsapp":true}}""")) {
            val waiting = repository(waiting = true, rules).also { it.currentRules() }
            assertFalse(waiting.socialMonitoringEnabled("whatsapp"))
            val shown = repository(waiting = false, rules).also { it.currentRules() }
            assertTrue(shown.socialMonitoringEnabled("whatsapp"))
        }
    }

    @Test
    fun `blocking and time limits do not wait`() {
        val open = """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00","schoolHours":{"start":"09:00","end":"15:00","days":[]}}"""
        val blocked = repository(
            waiting = true,
            """{$open,"appRules":[{"packageId":"com.game","appName":"Game","action":"block"}]}""",
        )
        assertEquals(Decision.BLOCK, blocked.evaluate("com.game"))
        assertEquals("the block is the app's own", Decision.ALLOW, blocked.evaluate("com.other"))

        val limited = repository(
            waiting = true,
            """{$open,"appRules":[{"packageId":"com.game","appName":"Game","action":"time_limit",""" +
                """"dailyLimitMinutes":1,"weekendDailyLimitMinutes":1}]}""",
        )
        assertEquals(Decision.ALLOW, limited.evaluate("com.game"))
        limited.onForegroundEvent("com.game", System.currentTimeMillis() - 3 * 60_000L)
        assertEquals(Decision.TIME_LIMIT_REACHED, limited.evaluate("com.game"))

        val clock = DateTimeFormatter.ofPattern("HH:mm")
        val from = LocalTime.now().minusHours(2).format(clock)
        val to = LocalTime.now().plusHours(2).format(clock)
        val bedtime = repository(waiting = true, """{"screenTime":{"bedtimeStart":"$from","bedtimeEnd":"$to"}}""")
        assertEquals(Decision.BLOCK, bedtime.evaluate("com.game"))
    }

    @Test
    fun `only location and Chat Check ask`() {
        val asks = Regex("""childNoticeWaiting\(\)|ChildNoticeStore\.isWaiting\(""")
        val callers = root().walkTopDown().filter { it.extension == "kt" && asks.containsMatchIn(it.readText()) }
        assertEquals(
            setOf(
                "AgentSettings.kt", // the question itself
                "RuleRepository.kt", // Chat Check
                "LocationService.kt", "LocationFallbackWorker.kt", "CommandDispatcher.kt", // location
                "CapabilityReporter.kt", // tells the parent
                "ChildNoticeReminder.kt", // tells the child
            ),
            callers.map { it.name }.toSet(),
        )
        assertEquals("only locate_now", 1, asks.findAll(source("commands/CommandDispatcher.kt")).count())
        assertTrue(asks.containsMatchIn(body("commands/CommandDispatcher.kt", "private fun locateNow(")))
        assertEquals("only the per-app chat switch", 1, asks.findAll(source("data/RuleRepository.kt")).count())
        for (asked in listOf("private fun requestUpdates(", "private fun askForFreshFixIfStale(")) {
            assertTrue(asked, asks.containsMatchIn(body("services/LocationService.kt", asked)))
        }
    }

    @Test
    fun `an SOS gets its location without waiting`() {
        // The SOS starts the service itself with ACTION_PING_NOW, which runs locateNowOnce and then flushes.
        assertTrue(source("sos/SosActivity.kt").contains("setAction(LocationService.ACTION_PING_NOW)"))
        for (step in listOf("private suspend fun locateNowOnce(", "private fun onLocation(", "suspend fun flushPings(")) {
            assertFalse(step, body("services/LocationService.kt", step).contains("childNotice"))
        }
    }

    /** From [signature] to the end of that member. */
    private fun body(path: String, signature: String): String =
        source(path).substringAfter(signature).substringBefore("\n    }\n").also { assertTrue(signature, it.length > 40) }

    private fun source(path: String): String = File(root(), path).readText().replace("\r\n", "\n")

    private fun root(): File = "src/main/java/com/familyshield/agent".let { path ->
        listOf(File(path), File("app/$path"), File("apps/child-android/app/$path")).first { it.exists() }
    }
}
