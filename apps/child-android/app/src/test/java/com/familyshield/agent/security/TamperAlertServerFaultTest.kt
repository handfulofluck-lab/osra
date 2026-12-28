package com.familyshield.agent.security

import java.io.IOException
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import retrofit2.HttpException
import retrofit2.Response

/** #1900: a protection alert outlives a server fault, not only a missing connection. */
class TamperAlertServerFaultTest {

    private fun http(code: Int) = HttpException(Response.error<Unit>(code, "{}".toResponseBody(null)))

    private fun actionAfter(tries: Int, error: Throwable) = TamperAlertWorker.retryActionFor(
        type = TamperAlertWorker.TYPE_VPN_REVOKED,
        runAttemptCount = tries,
        networkError = TamperAlertWorker.failedOnTheWay(error),
    )

    @Test
    fun `an alert is never given up while tries fail on the way`() {
        // Mutant: `error is IOException` alone (before this change) gives up after five 503 answers.
        val errors = listOf(IOException("offline")) + listOf(500, 502, 503, 504, 401, 408, 429).map(::http)
        for (error in errors) {
            for (tries in listOf(0, 5, 6, 500)) {
                assertEquals("$error after $tries", TamperAlertWorker.RetryAction.RETRY_LINEAR, actionAfter(tries, error))
            }
        }
    }

    @Test
    fun `an alert the server refuses is still given up after five retries`() {
        for (error in listOf(400, 403, 404, 422).map(::http) + IllegalStateException("bug")) {
            assertEquals("$error", TamperAlertWorker.RetryAction.RETRY_LINEAR, actionAfter(4, error))
            assertEquals("$error", TamperAlertWorker.RetryAction.GIVE_UP, actionAfter(5, error))
        }
    }

    @Test
    fun `the worker asks this rule`() {
        val source = java.io.File("src/main/java/com/familyshield/agent/security/TamperAlertWorker.kt").readText()
        assertTrue(source.contains("val networkError = !tlsError && failedOnTheWay(e)"))
    }
}
