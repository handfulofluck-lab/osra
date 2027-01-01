package com.familyshield.agent.data

import com.familyshield.agent.BuildConfig
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.ParentCallContactDto
import com.familyshield.agent.network.dto.ParentCallDto
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.network.dto.SchoolHoursDto
import com.familyshield.agent.network.dto.ScreenTimeRuleDto
import com.familyshield.agent.network.dto.WebFilterRuleDto
import com.familyshield.agent.social.SwitchOffMarks
import com.squareup.moshi.Moshi
import com.squareup.moshi.kotlin.reflect.KotlinJsonAdapterFactory
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

class RuleRepositoryRefreshTest {

    @Test
    fun `a switch that goes off is marked before the rules are stored or used, and never during a pause`() = runBlocking {
        // ADR-0094 §5. Mutant: marking after the save loses the "off" when the app is killed in between.
        for (paused in listOf(false, true)) {
            val api = Mockito.mock(ApiService::class.java)
            val settings = Mockito.mock(AgentSettings::class.java)
            val consent = Mockito.mock(ConsentState::class.java)
            val childId = AtomicReference<String?>(null)
            val initChildIdRead = CountDownLatch(1)
            val marks = SwitchOffMarks(null) { 1_000L }
            var markedAtSave: Set<String>? = null
            Mockito.`when`(settings.childId()).thenAnswer { childId.get().also { initChildIdRead.countDown() } }
            Mockito.`when`(consent.isPaused()).thenReturn(paused)
            Mockito.`when`(settings.saveRulesJson(Mockito.anyString())).thenAnswer { markedAtSave = marks.toDelete().keys; Unit }
            Mockito.`when`(api.getRules("child-1")).thenReturn(RuleSetDto(socialMonitoring = mapOf("telegram" to false, "sms" to true)))
            val moshi = Moshi.Builder().addLast(KotlinJsonAdapterFactory()).build()
            val repository = RuleRepository(
                api, settings, moshi, Mockito.mock(BlocklistStore::class.java), null, consent, Mockito.mock(PackageFacts::class.java), marks,
            )
            assertTrue(initChildIdRead.await(2, TimeUnit.SECONDS))
            childId.set("child-1")
            repository.refresh()
            assertEquals("paused: $paused", if (paused) emptySet() else setOf("telegram"), markedAtSave)
        }
    }

    @Test
    fun `a failed rules save returns null then a retry succeeds only after persistence`() = runBlocking {
        // #1151 review mutant: returning the fetched DTO after saveRulesJson throws makes the
        // worker report success even though no durable rules exist for the next process start.
        val api = Mockito.mock(ApiService::class.java)
        val settings = Mockito.mock(AgentSettings::class.java)
        val blocklist = Mockito.mock(BlocklistStore::class.java)
        val consent = Mockito.mock(ConsentState::class.java)
        val packageFacts = Mockito.mock(PackageFacts::class.java)
        val childId = AtomicReference<String?>(null)
        val initChildIdRead = CountDownLatch(1)
        val writes = AtomicInteger(0)
        val updated = RuleSetDto(rulesVersion = 7)
        Mockito.`when`(settings.childId()).thenAnswer {
            val current = childId.get()
            initChildIdRead.countDown()
            current
        }
        Mockito.`when`(settings.rulesJson()).thenReturn(null)
        Mockito.`when`(api.getRules("child-1")).thenReturn(updated)
        Mockito.`when`(settings.saveRulesJson(Mockito.anyString())).thenAnswer {
            if (writes.incrementAndGet() == 1) throw IOException("synthetic disk-full") else Unit
        }
        val moshi = Moshi.Builder().addLast(KotlinJsonAdapterFactory()).build()
        val repository = RuleRepository(api, settings, moshi, blocklist, null, consent, packageFacts)
        // Prove the init refresh read null before the explicit retries set a child. A sleep only made
        // the third save disappear on a fast machine; it could not establish that ordering (#1151 review).
        assertTrue("init coroutine never read the initial child id", initChildIdRead.await(2, TimeUnit.SECONDS))
        childId.set("child-1")

        assertNull(repository.refresh())
        assertNull(repository.cachedRules())
        assertSame(updated, repository.refresh())
        assertSame(updated, repository.cachedRules())
        Mockito.verify(settings, Mockito.times(2)).saveRulesJson(Mockito.anyString())
        Mockito.verify(settings, Mockito.times(1)).saveAppliedRulesVersion(7)
    }

    @Test
    fun `no rules yet means nothing stored, not rules that cannot be read`() = runBlocking {
        // #2133. Mutants: `cached == null` alone answers yes for damaged and unreadable rules, and then a real
        // block goes unreported; forgetting to reset it after the unlink answers no for the next pairing.
        fun repository(stored: () -> String?): RuleRepository {
            val settings = Mockito.mock(AgentSettings::class.java)
            runBlocking { Mockito.`when`(settings.rulesJson()).thenAnswer { stored() } }
            return RuleRepository(
                Mockito.mock(ApiService::class.java), settings, Moshi.Builder().addLast(KotlinJsonAdapterFactory()).build(),
                Mockito.mock(BlocklistStore::class.java), null, Mockito.mock(ConsentState::class.java), Mockito.mock(PackageFacts::class.java),
            )
        }
        assertTrue(repository { null }.noRulesYet())
        assertEquals(false, repository { "{damaged" }.noRulesYet())
        assertEquals(false, repository { throw IOException("synthetic") }.noRulesYet())
        val paired = repository { "{\"rulesVersion\":3}" }
        assertEquals(false, paired.noRulesYet())
        paired.forgetRules()
        assertTrue(paired.noRulesYet())
    }

    @Test
    fun `refresh replaces cached and persisted parent contacts as part of the whole DTO`() = runBlocking {
        // Mutant: merging parentCall contacts, or persisting only the old DTO, leaves Mom after the replacement.
        val api = Mockito.mock(ApiService::class.java)
        val settings = Mockito.mock(AgentSettings::class.java)
        val blocklist = Mockito.mock(BlocklistStore::class.java)
        val consent = Mockito.mock(ConsentState::class.java)
        val packageFacts = Mockito.mock(PackageFacts::class.java)
        val childId = AtomicReference<String?>(null)
        val initChildIdRead = CountDownLatch(1)
        val savedJson = mutableListOf<String>()
        val mom = ParentCallContactDto(displayName = "Mom", phoneE164 = "+15550100001")
        val dad = ParentCallContactDto(displayName = "Dad", phoneE164 = "+15550100002")
        val initial = RuleSetDto(rulesVersion = 1, parentCall = ParentCallDto(listOf(mom)))
        val replacement = RuleSetDto(rulesVersion = 2, parentCall = ParentCallDto(listOf(dad)))
        Mockito.`when`(settings.childId()).thenAnswer {
            val current = childId.get()
            initChildIdRead.countDown()
            current
        }
        Mockito.`when`(settings.rulesJson()).thenReturn(null)
        Mockito.`when`(settings.saveRulesJson(Mockito.anyString())).thenAnswer {
            savedJson.add(it.getArgument(0))
            Unit
        }
        Mockito.`when`(api.getRules("child-1")).thenReturn(initial, replacement)
        val moshi = Moshi.Builder().addLast(KotlinJsonAdapterFactory()).build()
        val repository = RuleRepository(api, settings, moshi, blocklist, null, consent, packageFacts)
        assertTrue("init coroutine never read the initial child id", initChildIdRead.await(2, TimeUnit.SECONDS))
        childId.set("child-1")

        assertSame(initial, repository.refresh())
        assertSame(replacement, repository.refresh())

        assertEquals(listOf(dad), repository.cachedRules()?.parentCall?.contacts)
        val persisted = moshi.adapter(RuleSetDto::class.java).fromJson(savedJson.last())
        assertEquals(listOf(dad), persisted?.parentCall?.contacts)
        Mockito.verify(settings, Mockito.times(2)).saveRulesJson(Mockito.anyString())
    }

    @Test
    fun `the settings period comes with the rules, before collection starts again`() = runBlocking {
        val settings = Mockito.mock(AgentSettings::class.java)
        val consent = Mockito.mock(ConsentState::class.java)
        val repository = repositoryAnswering(settings, consent, RuleSetDto(consentPeriod = "p1", service = "running", serviceVersion = 4), RuleSetDto())
        Mockito.`when`(settings.rulesPairing()).thenReturn(3, 4) // mutant: asking for it when the answer is there
        Mockito.`when`(settings.childId()).thenReturn("child-1")
        repository.refresh()
        val order = Mockito.inOrder(settings, consent)
        order.verify(settings).saveConsentPeriod("p1", 3)
        order.verify(settings).hearPlan("running", 4, 3)
        order.verify(consent).onRulesRead()
        repository.refresh() // a server that does not say: what the phone knows stays
        Mockito.verify(settings, Mockito.times(1)).saveConsentPeriod(Mockito.anyString(), Mockito.any())
        Mockito.verify(settings, Mockito.never()).forgetConsentPeriod()
    }

    @Test
    fun `the period of a child from the pairing before is not taken over`() = runBlocking {
        val settings = Mockito.mock(AgentSettings::class.java)
        val repository = repositoryAnswering(settings, Mockito.mock(ConsentState::class.java), RuleSetDto(consentPeriod = "p1"))
        Mockito.`when`(settings.childId()).thenReturn("child-1", "child-2")
        repository.refresh()
        Mockito.verify(settings, Mockito.never()).saveConsentPeriod(Mockito.anyString(), Mockito.any())
        Mockito.verify(settings, Mockito.never()).hearPlan(Mockito.any(), Mockito.any(), Mockito.any())
    }

    /** Its own first refresh, which it starts by itself, finds no child and has ended. */
    private fun repositoryAnswering(settings: AgentSettings, consent: ConsentState, vararg answers: RuleSetDto): RuleRepository {
        val api = Mockito.mock(ApiService::class.java)
        runBlocking { Mockito.`when`(api.getRules("child-1")).thenReturn(answers.first(), *answers.drop(1).toTypedArray()) }
        val read = CountDownLatch(1)
        runBlocking { Mockito.`when`(settings.childId()).thenAnswer { read.countDown(); null } }
        val moshi = Moshi.Builder().addLast(KotlinJsonAdapterFactory()).build()
        val repository = RuleRepository(
            api, settings, moshi, Mockito.mock(BlocklistStore::class.java), null, consent, Mockito.mock(PackageFacts::class.java),
        )
        assertTrue(read.await(2, TimeUnit.SECONDS))
        return repository
    }

    @Test
    fun `an optional category reaches the filter and the saved rules only in the Full build`() = runBlocking {
        // Karim, 25 Dec. Mutant: returning api.getRules() unchanged keeps the category in the store build;
        // dropping it in every build fails the Full run of this same test.
        val api = Mockito.mock(ApiService::class.java)
        val settings = Mockito.mock(AgentSettings::class.java)
        val blocklist = Mockito.mock(BlocklistStore::class.java)
        val childId = AtomicReference<String?>(null)
        val initChildIdRead = CountDownLatch(1)
        val savedJson = mutableListOf<String>()
        Mockito.`when`(settings.childId()).thenAnswer {
            val current = childId.get()
            initChildIdRead.countDown()
            current
        }
        Mockito.`when`(settings.rulesJson()).thenReturn(null)
        Mockito.`when`(settings.saveRulesJson(Mockito.anyString())).thenAnswer {
            savedJson.add(it.getArgument(0))
            Unit
        }
        Mockito.`when`(api.getRules("child-1")).thenReturn(
            RuleSetDto(rulesVersion = 3, webFilter = WebFilterRuleDto(blockedCategories = listOf("gambling", " LGBT"))),
        )
        val moshi = Moshi.Builder().addLast(KotlinJsonAdapterFactory()).build()
        val repository = RuleRepository(
            api, settings, moshi, blocklist, null, Mockito.mock(ConsentState::class.java), Mockito.mock(PackageFacts::class.java),
        )
        assertTrue("init coroutine never read the initial child id", initChildIdRead.await(2, TimeUnit.SECONDS))
        childId.set("child-1")

        repository.refresh()

        val expected = if (BuildConfig.CAPTURE_CALL_SMS) listOf("gambling", " LGBT") else listOf("gambling")
        assertEquals(expected, repository.cachedRules()?.webFilter?.blockedCategories)
        assertEquals(expected, moshi.adapter(RuleSetDto::class.java).fromJson(savedJson.last())?.webFilter?.blockedCategories)
        Mockito.verify(blocklist).refresh(expected)
        Unit
    }

    @Test
    fun `cold start verdict waits for persisted rules instead of failing closed while disk load is in flight`() = runBlocking {
        // osra-security#125 mutant: removing synchronous disk load from verdict() lets verdict() read
        // cached == null while init's coroutine is still reading DataStore and return BLOCK for Chrome.
        val api = Mockito.mock(ApiService::class.java)
        val settings = Mockito.mock(AgentSettings::class.java)
        val blocklist = Mockito.mock(BlocklistStore::class.java)
        val consent = Mockito.mock(ConsentState::class.java)
        val packageFacts = object : PackageFacts {
            override fun isSystemApp(pkg: String) = false
            override fun dialerRoleHolders() = emptySet<String>()
        }
        val moshi = Moshi.Builder().addLast(KotlinJsonAdapterFactory()).build()
        val persistedRules = RuleSetDto(
            rulesVersion = 4,
            screenTime = ScreenTimeRuleDto(
                dailyLimitMinutes = 10_080,
                weekendLimitMinutes = 10_080,
                bedtimeStart = "00:00",
                bedtimeEnd = "00:00",
                schoolHours = SchoolHoursDto(days = emptyList()),
            ),
        )
        val persistedJson = moshi.adapter(RuleSetDto::class.java).toJson(persistedRules)
        val diskReadStarted = CountDownLatch(1)
        val allowDiskReadToFinish = CountDownLatch(1)
        val diskReads = AtomicInteger(0)

        Mockito.`when`(settings.isManagedWhenAlreadyActiveSync()).thenReturn(true)
        Mockito.`when`(consent.isPaused()).thenReturn(false)
        Mockito.`when`(blocklist.apps()).thenReturn(emptyMap())
        Mockito.`when`(settings.childId()).thenReturn(null)
        Mockito.`when`(settings.rulesJson()).thenAnswer {
            diskReads.incrementAndGet()
            diskReadStarted.countDown()
            assertTrue("test disk read timed out", allowDiskReadToFinish.await(3, TimeUnit.SECONDS))
            persistedJson
        }

        val repository = RuleRepository(api, settings, moshi, blocklist, null, consent, packageFacts)
        assertTrue("init never started disk load", diskReadStarted.await(2, TimeUnit.SECONDS))

        // Release the in-flight disk read shortly after verdict() begins, simulating a cold-start event
        // arriving mid-read. Without synchronous coordination verdict() returns BLOCK immediately.
        val releaser = Thread {
            Thread.sleep(75)
            allowDiskReadToFinish.countDown()
        }
        releaser.start()
        try {
            val verdict = repository.verdict("com.android.chrome")
            assertEquals("persisted rules allow Chrome; cold start must not fail closed", RuleRepository.Decision.ALLOW, verdict.decision)
            assertEquals("disk rules must be read once on cold start", 1, diskReads.get())
        } finally {
            allowDiskReadToFinish.countDown()
            releaser.join(2_000)
        }
    }

    @Test
    fun `cold start still fails closed when paired device genuinely has no persisted rules and caches the miss`() = runBlocking {
        // AND-03 mutant: treating an absent disk file as ALLOW breaks fail-closed before first rule sync;
        // failing to record the completed miss re-reads DataStore on every accessibility event.
        val api = Mockito.mock(ApiService::class.java)
        val settings = Mockito.mock(AgentSettings::class.java)
        val blocklist = Mockito.mock(BlocklistStore::class.java)
        val consent = Mockito.mock(ConsentState::class.java)
        val packageFacts = object : PackageFacts {
            override fun isSystemApp(pkg: String) = false
            override fun dialerRoleHolders() = emptySet<String>()
        }
        val moshi = Moshi.Builder().addLast(KotlinJsonAdapterFactory()).build()
        val diskReads = AtomicInteger(0)

        Mockito.`when`(settings.isManagedWhenAlreadyActiveSync()).thenReturn(true)
        Mockito.`when`(consent.isPaused()).thenReturn(false)
        Mockito.`when`(settings.childId()).thenReturn(null)
        Mockito.`when`(settings.rulesJson()).thenAnswer {
            diskReads.incrementAndGet()
            null
        }

        val repository = RuleRepository(api, settings, moshi, blocklist, null, consent, packageFacts)
        assertEquals(RuleRepository.Decision.BLOCK, repository.verdict("com.android.chrome").decision)
        assertEquals(RuleRepository.Decision.BLOCK, repository.verdict("com.android.chrome").decision)
        assertEquals("genuinely absent rules must only trigger one disk read per process", 1, diskReads.get())
    }

    @Test
    fun `transient disk read failure fails closed once and retries on the next verdict`() = runBlocking {
        // Mutant: marking diskLoadAttempted = true even when rulesJson() throws permanently poisons
        // the process into blocking every app after a transient cold-start IO error.
        val api = Mockito.mock(ApiService::class.java)
        val settings = Mockito.mock(AgentSettings::class.java)
        val blocklist = Mockito.mock(BlocklistStore::class.java)
        val consent = Mockito.mock(ConsentState::class.java)
        val packageFacts = object : PackageFacts {
            override fun isSystemApp(pkg: String) = false
            override fun dialerRoleHolders() = emptySet<String>()
        }
        val moshi = Moshi.Builder().addLast(KotlinJsonAdapterFactory()).build()
        val persistedRules = RuleSetDto(
            rulesVersion = 5,
            screenTime = ScreenTimeRuleDto(
                dailyLimitMinutes = 10_080,
                weekendLimitMinutes = 10_080,
                bedtimeStart = "00:00",
                bedtimeEnd = "00:00",
                schoolHours = SchoolHoursDto(days = emptyList()),
            ),
        )
        val persistedJson = moshi.adapter(RuleSetDto::class.java).toJson(persistedRules)
        val attempts = AtomicInteger(0)
        val firstFailureDone = CountDownLatch(1)

        Mockito.`when`(settings.isManagedWhenAlreadyActiveSync()).thenReturn(true)
        Mockito.`when`(consent.isPaused()).thenReturn(false)
        Mockito.`when`(blocklist.apps()).thenReturn(emptyMap())
        Mockito.`when`(settings.childId()).thenReturn(null)
        Mockito.`when`(settings.rulesJson()).thenAnswer {
            if (attempts.incrementAndGet() == 1) {
                firstFailureDone.countDown()
                throw IOException("transient datastore error")
            }
            persistedJson
        }

        val repository = RuleRepository(api, settings, moshi, blocklist, null, consent, packageFacts)
        assertTrue("init never attempted disk read", firstFailureDone.await(2, TimeUnit.SECONDS))
        // After init's transient IOException, the next verdict retries disk load and recovers cleanly.
        assertEquals(RuleRepository.Decision.ALLOW, repository.verdict("com.android.chrome").decision)
        assertEquals(2, attempts.get())
    }

    @Test
    fun `forgetRules clears cached rules and prevents stale disk rules from repopulating cache`() = runBlocking {
        // Mutant: leaving cached non-null or letting a subsequent verdict reload stale rules after
        // unlink would keep enforcing an old family's rule set.
        val api = Mockito.mock(ApiService::class.java)
        val settings = Mockito.mock(AgentSettings::class.java)
        val blocklist = Mockito.mock(BlocklistStore::class.java)
        val consent = Mockito.mock(ConsentState::class.java)
        val packageFacts = Mockito.mock(PackageFacts::class.java)
        val moshi = Moshi.Builder().addLast(KotlinJsonAdapterFactory()).build()
        val persistedRules = RuleSetDto(rulesVersion = 8)
        val persistedJson = AtomicReference<String?>(moshi.adapter(RuleSetDto::class.java).toJson(persistedRules))
        val initReadDone = CountDownLatch(1)

        Mockito.`when`(settings.childId()).thenReturn(null)
        Mockito.`when`(settings.isManagedWhenAlreadyActiveSync()).thenReturn(false)
        Mockito.`when`(consent.isPaused()).thenReturn(false)
        Mockito.`when`(settings.rulesJson()).thenAnswer {
            val v = persistedJson.get()
            initReadDone.countDown()
            v
        }
        Mockito.`when`(settings.forgetRules()).thenAnswer {
            persistedJson.set(null)
            Unit
        }

        val repository = RuleRepository(api, settings, moshi, blocklist, null, consent, packageFacts)
        assertTrue("init never read persisted rules", initReadDone.await(2, TimeUnit.SECONDS))
        assertEquals(8, repository.currentRules()?.rulesVersion)

        repository.forgetRules()
        assertNull(repository.cachedRules())
        assertNull(repository.currentRules())
    }
}
