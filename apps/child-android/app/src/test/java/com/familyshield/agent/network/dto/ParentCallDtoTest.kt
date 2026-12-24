package com.familyshield.agent.network.dto

import com.squareup.moshi.Moshi
import com.squareup.moshi.kotlin.reflect.KotlinJsonAdapterFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ParentCallDtoTest {

    private val adapter = Moshi.Builder()
        .addLast(KotlinJsonAdapterFactory())
        .build()
        .adapter(RuleSetDto::class.java)

    @Test
    fun `legacy rules without parentCall default to no contacts`() {
        // Mutant: a non-defaulted parentCall makes old persisted/server payloads fail to decode.
        val rules = adapter.fromJson("""{"id":"legacy","childId":"child-1"}""")

        assertTrue(rules?.parentCall?.contacts?.isEmpty() == true)
    }

    @Test
    fun `parentCall without contacts defaults to an empty contact list`() {
        // Mutant: a non-defaulted contacts field rejects an otherwise valid empty parentCall object.
        val rules = adapter.fromJson("""{"parentCall":{}}""")

        assertTrue(rules?.parentCall?.contacts?.isEmpty() == true)
    }

    @Test
    fun `parentCall contacts retain display names and raw E164 numbers`() {
        // Mutant: flattening the nested object or formatting phoneE164 during parsing loses the API contract.
        val rules = adapter.fromJson(
            """
            {
              "parentCall": {
                "contacts": [
                  {"displayName":"Mom","phoneE164":"+15550100001"},
                  {"displayName":"Dad","phoneE164":"+15550100002"}
                ]
              }
            }
            """.trimIndent(),
        )

        assertEquals(
            listOf(
                ParentCallContactDto(displayName = "Mom", phoneE164 = "+15550100001"),
                ParentCallContactDto(displayName = "Dad", phoneE164 = "+15550100002"),
            ),
            rules?.parentCall?.contacts,
        )
    }
}
