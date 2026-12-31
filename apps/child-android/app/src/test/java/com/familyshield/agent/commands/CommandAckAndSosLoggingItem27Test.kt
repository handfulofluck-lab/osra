package com.familyshield.agent.commands

import com.familyshield.agent.network.dto.CommandAckDto
import com.familyshield.agent.sos.SosSendLogger
import java.io.File
import java.io.IOException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import retrofit2.HttpException
import retrofit2.Response

/**
 * #1305 Item 27: command fetch/ack logging, bounded ack retry, inline ack awaiting,
 * bonus_time rules refresh, and status-only SOS send logging.
 */
class CommandAckAndSosLoggingItem27Test {

    private fun sourceFile(relPath: String): File {
        var dir = File(System.getProperty("user.dir") ?: ".")
        repeat(6) {
            val direct = File(dir, relPath)
            if (direct.exists()) return direct
            val nested = File(dir, "apps/child-android/$relPath")
            if (nested.exists()) return nested
            dir = dir.parentFile ?: return direct
        }
        return File(relPath)
    }

    @Test
    fun `CommandAckSender retries once on transient failure and logs status-only lines on success`() = runBlocking {
        var attempts = 0
        val warnings = mutableListOf<String>()
        val infos = mutableListOf<String>()
        val delays = mutableListOf<Long>()

        val sender = CommandAckSender(
            send = { _, _ ->
                attempts += 1
                if (attempts == 1) throw IOException("temporary socket drop")
            },
            log = { msg, _ -> warnings += msg },
            infoLog = { msg -> infos += msg },
            maxAttempts = 2,
            retryDelayMs = 250L,
            delayFn = { ms -> delays += ms },
        )

        sender.sendOnce("cmd-12345678-secret", CommandAckDto(status = "ok", detail = mapOf("code" to "99887766")))

        assertEquals(2, attempts)
        assertEquals(listOf(250L), delays)
        assertEquals(1, warnings.size)
        assertTrue(warnings[0].contains("command ack id=cmd-1234 status=ok attempt=1 result=failed error=IOException"))
        assertEquals(1, infos.size)
        assertEquals("command ack id=cmd-1234 status=ok attempt=2 result=ok", infos[0])
        assertFalse(warnings[0].contains("99887766"))
        assertFalse(infos[0].contains("99887766"))
    }

    @Test
    fun `CommandAckSender does not retry non-retryable 4xx HttpException`() = runBlocking {
        var attempts = 0
        val warnings = mutableListOf<String>()
        val delays = mutableListOf<Long>()

        val sender = CommandAckSender(
            send = { _, _ ->
                attempts += 1
                val errBody = """{"error":"no_delivered_command"}""".toResponseBody("application/json".toMediaType())
                throw HttpException(Response.error<Unit>(404, errBody))
            },
            log = { msg, _ -> warnings += msg },
            infoLog = {},
            maxAttempts = 2,
            retryDelayMs = 250L,
            delayFn = { ms -> delays += ms },
        )

        sender.sendOnce("cmd-99999999", CommandAckDto(status = "ok"))

        assertEquals(1, attempts)
        assertTrue(delays.isEmpty())
        assertEquals(1, warnings.size)
        assertTrue(warnings[0].contains("result=failed http=404"))
    }

    @Test
    fun `CommandLogFormat fetchLine logs source, http status, count and types without payload`() {
        val line = CommandLogFormat.fetchLine("poller", 200, listOf("bonus_time", "lock"))
        assertEquals("command fetch source=poller http=200 count=2 types=bonus_time,lock", line)
    }

    @Test
    fun `SosSendLogger emits status-only lines for start, ok, HTTP error, and IO error without PII`() {
        assertEquals("sos send started hasFix=true", SosSendLogger.startedLine(hasFix = true))
        assertEquals("sos send started hasFix=false", SosSendLogger.startedLine(hasFix = false))
        assertEquals("sos send result=ok", SosSendLogger.successLine())

        val errBody = """{"error":"server_error"}""".toResponseBody("application/json".toMediaType())
        val httpErr = HttpException(Response.error<Unit>(503, errBody))
        assertEquals("sos send result=failed http=503", SosSendLogger.failureLine(httpErr))
        assertEquals("sos send result=failed error=IOException", SosSendLogger.failureLine(IOException("timeout")))
    }

    @Test
    fun `CommandDispatcher bonus_time refreshes rules and pollers await dispatchAndAck with fetch logging`() {
        val dispatcher = sourceFile("app/src/main/java/com/familyshield/agent/commands/CommandDispatcher.kt").readText()
        val poller = sourceFile("app/src/main/java/com/familyshield/agent/commands/CommandPoller.kt").readText()
        val location = sourceFile("app/src/main/java/com/familyshield/agent/services/LocationService.kt").readText()
        val sos = sourceFile("app/src/main/java/com/familyshield/agent/sos/SosActivity.kt").readText() +
            sourceFile("app/src/main/java/com/familyshield/agent/sos/SosDelivery.kt").readText()

        // bonus_time must refresh rules so appliedRulesVersion catches up after POST /controls/children/:id/bonus
        val bonusBlock = dispatcher.substringAfter("\"bonus_time\"").substringBefore("\"wind_down\"")
        assertTrue("bonus_time handler must call rules.refreshAsync()", bonusBlock.contains("rules.refreshAsync()"))
        assertTrue("CommandDispatcher must expose suspend dispatchAndAck", dispatcher.contains("suspend fun dispatchAndAck("))
        assertTrue("CommandDispatcher must configure 1 bounded ack retry (maxAttempts = 2)", dispatcher.contains("maxAttempts = 2"))

        // Both pollers must await dispatchAndAck and log fetched commands
        assertTrue(poller.contains("dispatcher.dispatchAndAck("))
        assertTrue(poller.contains("CommandLogFormat.fetchLine(\"poller\""))
        assertTrue(location.contains("dispatcher.dispatchAndAck("))
        assertTrue(location.contains("CommandLogFormat.fetchLine(\"location\""))

        // SosActivity must log start, success, and failure via SosSendLogger without passing raw throwables
        assertTrue(sos.contains("SosSendLogger.startedLine("))
        assertTrue(sos.contains("SosSendLogger.successLine()"))
        assertTrue(sos.contains("Log.w(TAG, SosSendLogger.failureLine(err))"))

        // Codex #1389 review finding 1: both pollers must route through CommandBatchRunner.dispatchAll
        // (preserving CancellationException) and LocationService.pollCommandsOnce must rethrow CancellationException.
        assertTrue(poller.contains("CommandBatchRunner.dispatchAll("))
        assertFalse(
            "CommandPoller must not wrap dispatchAndAck in runCatching",
            poller.substringAfter("pollOnce()").substringBefore("onPollAnswer(").contains("runCatching"),
        )
        val locationPoll = location.substringAfter("internal suspend fun pollCommandsOnce()")
            .substringBefore("private suspend fun tamperChecksOnce()")
        assertTrue(locationPoll.contains("CommandBatchRunner.dispatchAll("))
        assertTrue(locationPoll.contains("catch (e: CancellationException)"))
        assertTrue(locationPoll.contains("throw e"))
        assertFalse(
            "LocationService.pollCommandsOnce must not wrap dispatchAndAck in runCatching",
            locationPoll.contains("runCatching"),
        )

        // Codex #1389 review finding 2: failure sinks must log closed status fields only (no raw throwable to Log.w)
        assertTrue(dispatcher.contains("log = { message, _ -> Log.w(TAG, message) }"))
        assertFalse(dispatcher.contains("Log.w(TAG, message, error)"))
        assertTrue(poller.contains("Log.w(TAG, CommandLogFormat.dispatchFailureLine(command.type, error))"))
        assertTrue(locationPoll.contains("Log.w(TAG, com.familyshield.agent.commands.CommandLogFormat.dispatchFailureLine(command.type, error))"))
    }

    @Test
    fun `cancelling during a suspended inline ack propagates cancellation and never dispatches the second command`() = runBlocking {
        val ackStarted = CompletableDeferred<Unit>()
        val holdAck = CompletableDeferred<Unit>()
        val dispatched = mutableListOf<String>()
        val failures = mutableListOf<String>()

        val ackSender = CommandAckSender(
            send = { _, _ ->
                ackStarted.complete(Unit)
                holdAck.await()
            },
            log = { msg, _ -> failures += msg },
            maxAttempts = 2,
        )

        val job = launch {
            CommandBatchRunner.dispatchAll(
                commands = listOf("cmd-first" to "lock", "cmd-second" to "bonus_time"),
                dispatchOne = { (id, type) ->
                    dispatched += "$id:$type"
                    ackSender.sendOnce(id, CommandAckDto(status = "ok"))
                },
                onFailure = { (_, type), err ->
                    failures += CommandLogFormat.dispatchFailureLine(type, err)
                },
            )
        }

        ackStarted.await()
        job.cancel()
        job.join()

        assertTrue("batch coroutine must end cancelled", job.isCancelled)
        // Mutant: catch CancellationException inside dispatchAll (e.g. runCatching) and cmd-second runs.
        assertEquals(listOf("cmd-first:lock"), dispatched)
        assertTrue("cancellation must not be logged as a command failure", failures.isEmpty())
    }

    @Test
    fun `non-cancellation dispatch failures keep closed status fields and never leak synthetic exception messages`() = runBlocking {
        val secret = "SYNTHETIC_SECRET_ERR_999"
        val dispatched = mutableListOf<String>()
        val logged = mutableListOf<String>()

        CommandBatchRunner.dispatchAll(
            commands = listOf("lock", "bonus_time"),
            dispatchOne = { type ->
                dispatched += type
                if (type == "lock") throw IOException(secret)
            },
            onFailure = { type, err ->
                logged += CommandLogFormat.dispatchFailureLine(type, err)
            },
        )

        assertEquals(listOf("lock", "bonus_time"), dispatched)
        assertEquals(listOf("command dispatch type=lock result=failed error=IOException"), logged)
        assertFalse(logged.single().contains(secret))

        // Verify ack and SOS failure formatters also omit the synthetic exception message
        val ackLogs = mutableListOf<String>()
        val sender = CommandAckSender(
            send = { _, _ -> throw IOException(secret) },
            log = { msg, _ -> ackLogs += msg },
            maxAttempts = 1,
        )
        sender.sendOnce("cmd-secret-test", CommandAckDto(status = "ok"))
        assertEquals(1, ackLogs.size)
        assertTrue(ackLogs.single().contains("result=failed error=IOException"))
        assertFalse(ackLogs.single().contains(secret))

        val sosLine = SosSendLogger.failureLine(IOException(secret))
        assertEquals("sos send result=failed error=IOException", sosLine)
        assertFalse(sosLine.contains(secret))
    }
}
