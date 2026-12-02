package com.familyshield.agent.data

import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.ParentCallContactDto
import com.familyshield.agent.network.dto.ParentCallDto
import com.familyshield.agent.network.dto.RuleSetDto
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
}
