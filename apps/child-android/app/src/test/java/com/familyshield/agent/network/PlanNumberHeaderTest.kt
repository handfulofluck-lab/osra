package com.familyshield.agent.network

import org.junit.Assert.assertEquals
import org.junit.Test
import retrofit2.http.Header

/** ADR-0099: which requests may name the plan number. SOS, ringing and removal never do and are never held back. */
class PlanNumberHeaderTest {
    @Test
    fun `only what a child's phone collected carries the number, as x-osra-service-version`() {
        val carrying = ApiService::class.java.declaredMethods.filterNot { it.isSynthetic }.mapNotNull { method ->
            val header = method.parameters.mapNotNull { it.getAnnotation(Header::class.java)?.value }
                .filter { it.equals("x-osra-service-version", ignoreCase = true) }
            if (header.isEmpty()) null else method.name.substringBefore('$')
        }.toSortedSet()
        assertEquals(EXPECTED.toSortedSet(), carrying)
    }

    private companion object {
        val EXPECTED = listOf(
            "postActivityEvents", "postInternalAlert", "postLocationPings", "postSearchEvent",
            "postSocialContext", "postSocialScanBatch", "postTelemetry",
        )
    }
}
