package com.familyshield.agent.commands

import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Mutants: repeat a completed action, allow it after a relock or an older timestamp, race the record,
 * remember a refusal, refuse a new Unlock when memory fails, or keep the old pairing's completion.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class CommandCompletionStoreTest {
    private val context = RuntimeEnvironment.getApplication()

    @Before
    fun setUp() = CommandCompletionStore.clear(context)

    @After
    fun tearDown() = CommandCompletionStore.clear(context)

    @Test
    fun `the same unlock is confirmed once from the durable record`() {
        var runs = 0
        val action = {
            runs += 1
            CommandOutcome.Applied()
        }

        val first = CommandCompletionStore.execute(context, "unlock", "unlock-1", action = action)
        val second = CommandCompletionStore.execute(context, "unlock", "unlock-1", action = action)

        assertEquals(1, runs)
        assertTrue(first is CommandOutcome.Applied)
        assertTrue(second is CommandOutcome.Applied)
        assertEquals(
            mapOf(CommandCompletionStore.DETAIL_ALREADY_APPLIED to "true"),
            (second as CommandOutcome.Applied).detail,
        )
    }

    @Test
    fun `a local relock refuses the old unlock instead of opening again`() {
        var runs = 0
        val action = {
            runs += 1
            CommandOutcome.Applied()
        }
        CommandCompletionStore.execute(context, "unlock", "unlock-old", action = action)
        CommandCompletionStore.execute(context, "lock", null, action = action)

        val repeated = CommandCompletionStore.execute(context, "unlock", "unlock-old", action = action)

        assertEquals(2, runs)
        assertEquals(
            CommandOutcome.Refused(CommandCompletionStore.REASON_SUPERSEDED),
            repeated,
        )
    }

    @Test
    fun `a later lock command refuses the earlier unlock`() {
        var runs = 0
        val action = {
            runs += 1
            CommandOutcome.Applied()
        }
        CommandCompletionStore.execute(context, "unlock", "unlock-old", action = action)
        CommandCompletionStore.execute(context, "lock", "lock-new", action = action)

        val repeated = CommandCompletionStore.execute(context, "unlock", "unlock-old", action = action)

        assertEquals(2, runs)
        assertEquals(CommandOutcome.Refused(CommandCompletionStore.REASON_SUPERSEDED), repeated)
    }

    @Test
    fun `a delayed older command cannot undo a newer lock`() {
        var runs = 0
        val action = {
            runs += 1
            CommandOutcome.Applied()
        }
        CommandCompletionStore.execute(context, "unlock", "unlock-first", issuedAtMs = 1_000L, action = action)
        CommandCompletionStore.execute(context, "lock", "lock-newer", issuedAtMs = 2_000L, action = action)

        val repeated = CommandCompletionStore.execute(context, "unlock", "unlock-delayed", issuedAtMs = 1_500L, action = action)

        assertEquals(2, runs)
        assertEquals(CommandOutcome.Refused(CommandCompletionStore.REASON_SUPERSEDED), repeated)
    }

    @Test
    fun `two pollers applying one command still run it once`() {
        val start = CountDownLatch(1)
        val pool = Executors.newFixedThreadPool(2)
        var runs = 0
        val action = {
            runs += 1
            CommandOutcome.Applied()
        }
        val first = pool.submit<CommandOutcome> {
            start.await(5, TimeUnit.SECONDS)
            CommandCompletionStore.execute(context, "unlock", "unlock-race", action = action)
        }
        val second = pool.submit<CommandOutcome> {
            start.await(5, TimeUnit.SECONDS)
            CommandCompletionStore.execute(context, "unlock", "unlock-race", action = action)
        }
        try {
            start.countDown()
            val outcomes = listOf(first.get(5, TimeUnit.SECONDS), second.get(5, TimeUnit.SECONDS))

            assertEquals(1, runs)
            assertTrue(outcomes.all { it is CommandOutcome.Applied })
        } finally {
            pool.shutdownNow()
        }
    }

    @Test
    fun `a refused action does not become a completed command`() {
        var runs = 0
        val refused = CommandCompletionStore.execute(context, "lock", "lock-failed") {
            runs += 1
            CommandOutcome.Refused("lock_screen_unavailable")
        }
        val next = CommandCompletionStore.execute(context, "lock", "lock-failed") {
            runs += 1
            CommandOutcome.Applied()
        }

        assertEquals(CommandOutcome.Refused("lock_screen_unavailable"), refused)
        assertTrue(next is CommandOutcome.Applied)
        assertEquals(2, runs)
    }

    @Test
    fun `clearing pairing state forgets the old completion`() {
        var runs = 0
        val action = {
            runs += 1
            CommandOutcome.Applied()
        }
        CommandCompletionStore.execute(context, "unlock", "unlock-old-pairing", action = action)
        CommandCompletionStore.clear(context)

        val next = CommandCompletionStore.execute(context, "unlock", "unlock-old-pairing", action = action)

        assertTrue(next is CommandOutcome.Applied)
        assertEquals(2, runs)
    }

    @Test
    fun `failure to commit still applies and confirms a new unlock`() {
        val editor = Mockito.mock(SharedPreferences.Editor::class.java)
        val prefs = Mockito.mock(SharedPreferences::class.java)
        val broken = Mockito.mock(Context::class.java)
        Mockito.`when`(broken.getSharedPreferences(Mockito.anyString(), Mockito.anyInt())).thenReturn(prefs)
        Mockito.`when`(prefs.edit()).thenReturn(editor)
        Mockito.`when`(editor.putLong(Mockito.anyString(), Mockito.anyLong())).thenReturn(editor)
        Mockito.`when`(editor.putString(Mockito.anyString(), Mockito.anyString())).thenReturn(editor)
        Mockito.`when`(editor.commit()).thenReturn(false)

        var runs = 0
        val action = {
            runs += 1
            CommandOutcome.Applied()
        }
        val first = CommandCompletionStore.execute(broken, "unlock", "unlock-unrecorded", action = action)
        val second = CommandCompletionStore.execute(broken, "unlock", "unlock-unrecorded", action = action)

        assertTrue(first is CommandOutcome.Applied)
        assertTrue(second is CommandOutcome.Applied)
        assertEquals(2, runs)
    }

    @Test
    fun `unreadable memory still allows a new unlock`() {
        val broken = Mockito.mock(Context::class.java)
        Mockito.`when`(broken.getSharedPreferences(Mockito.anyString(), Mockito.anyInt()))
            .thenThrow(IllegalStateException("storage unreadable"))
        var runs = 0
        val action = {
            runs += 1
            CommandOutcome.Applied()
        }

        val first = CommandCompletionStore.execute(broken, "unlock", "unlock-new", action = action)
        val second = CommandCompletionStore.execute(broken, "unlock", "unlock-new", action = action)

        assertTrue(first is CommandOutcome.Applied)
        assertTrue(second is CommandOutcome.Applied)
        assertEquals(2, runs)
    }

    @Test
    fun `dispatcher memory wraps Lock and Unlock and pairing cleanup clears it`() {
        val dispatcher = sourceFile("app/src/main/java/com/familyshield/agent/commands/CommandDispatcher.kt")
        val settings = sourceFile("app/src/main/java/com/familyshield/agent/data/AgentSettings.kt")
        val body = dispatcher.substringAfter("private fun executeCommand").substringBefore("private fun runHandler")

        assertEquals("superseded_by_newer_command", CommandCompletionStore.REASON_SUPERSEDED)
        assertTrue(body.contains("if (type == \"lock\" || type == \"unlock\")"))
        assertTrue(body.contains("CommandCompletionStore.execute("))
        assertTrue(body.contains("action = {"))
        assertTrue(body.contains("issuedAtMs = issuedAtMs"))
        assertTrue(settings.contains("CommandCompletionStore.clear(context)"))
    }

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
