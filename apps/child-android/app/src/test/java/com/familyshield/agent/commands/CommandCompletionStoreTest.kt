package com.familyshield.agent.commands

import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.ProtectionEnd
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.DeviceUnlinker
import com.familyshield.agent.network.UnlinkPolicy
import com.familyshield.agent.network.dto.CommandAckDto
import com.familyshield.agent.network.dto.DeviceCommandDto
import com.familyshield.agent.security.DeviceAdminManager
import com.familyshield.agent.security.ParentPinStore
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.services.PositionUploads
import java.io.File
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.runBlocking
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
import retrofit2.Response

/**
 * Mutants: repeat a completed action, allow it after a relock or an older timestamp, race or evict the record,
 * lower the timestamp floor, remember a refusal, refuse a new Unlock when memory fails, recreate a receipt after cleanup,
 * leave an old Lock after pairing changes, or keep the old pairing's completion.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class CommandCompletionStoreTest {
    private val context = RuntimeEnvironment.getApplication()

    @Before
    fun setUp() {
        CommandCompletionStore.clear(context)
        LockState.clear(context)
        AccessibilityMonitorService.isRunning = true
    }

    @After
    fun tearDown() {
        CommandCompletionStore.clear(context)
        LockState.clear(context)
        AccessibilityMonitorService.isRunning = false
    }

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
        assertEquals(
            CommandOutcome.Refused(CommandCompletionStore.REASON_SUPERSEDED),
            repeated,
        )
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
        val refused = CommandCompletionStore.execute(context, "lock", "lock-failed", action = {
            runs += 1
            CommandOutcome.Refused("lock_screen_unavailable")
        })
        val next = CommandCompletionStore.execute(context, "lock", "lock-failed", action = {
            runs += 1
            CommandOutcome.Applied()
        })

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
    fun `an evicted unlock cannot reopen after newer locks`() {
        var runs = 0
        val action = {
            runs += 1
            CommandOutcome.Applied()
        }
        repeat(32) { index ->
            CommandCompletionStore.execute(context, "unlock", "unlock-$index", action = action)
        }
        val prefs = context.getSharedPreferences("osra_command_completion", Context.MODE_PRIVATE)
        val before = prefs.getStringSet("completed_ids", emptySet())!!.toSet()
        CommandCompletionStore.execute(context, "lock", "lock-new", action = action)
        val after = prefs.getStringSet("completed_ids", emptySet())!!.toSet()
        val evicted = (before - after).singleOrNull() ?: "unlock-0"

        val repeated = CommandCompletionStore.execute(context, "unlock", evicted, action = action)

        assertEquals(33, runs)
        assertEquals(
            CommandOutcome.Refused(CommandCompletionStore.REASON_SUPERSEDED),
            repeated,
        )
    }

    @Test
    fun `a command without time preserves the newer timestamp floor`() {
        var runs = 0
        val action = {
            runs += 1
            CommandOutcome.Applied()
        }
        CommandCompletionStore.execute(context, "lock", "lock-new", issuedAtMs = 2_000L, action = action)
        CommandCompletionStore.execute(context, "unlock", "unlock-untimed", action = action)

        val delayed = CommandCompletionStore.execute(context, "lock", "lock-delayed", issuedAtMs = 1_000L, action = action)

        assertEquals(2, runs)
        assertEquals(CommandOutcome.Refused(CommandCompletionStore.REASON_SUPERSEDED), delayed)
    }

    @Test
    fun `only the exact latest receipt says already applied`() {
        for (issuedAtMs in listOf<Long?>(null, 1_000L)) {
            CommandCompletionStore.clear(context)
            var runs = 0
            val action = {
                runs += 1
                CommandOutcome.Applied()
            }
            CommandCompletionStore.execute(context, "unlock", "unlock-a", issuedAtMs, action = action)
            CommandCompletionStore.execute(context, "unlock", "unlock-b", issuedAtMs, action = action)

            val older = CommandCompletionStore.execute(context, "unlock", "unlock-a", issuedAtMs, action = action)
            val latest = CommandCompletionStore.execute(context, "unlock", "unlock-b", issuedAtMs, action = action)

            assertEquals("issuedAtMs=$issuedAtMs", 2, runs)
            assertEquals(CommandOutcome.Refused(CommandCompletionStore.REASON_SUPERSEDED), older)
            assertEquals(
                CommandOutcome.Applied(mapOf(CommandCompletionStore.DETAIL_ALREADY_APPLIED to "true")),
                latest,
            )
        }
    }

    @Test
    fun `a completed Resume is not an Unlock receipt`() {
        var runs = 0
        val action = {
            runs += 1
            CommandOutcome.Applied()
        }
        CommandCompletionStore.execute(context, "resume", "shared-id", action = action)

        val outcome = CommandCompletionStore.execute(context, "unlock", "shared-id", action = action)

        assertEquals(1, runs)
        assertEquals(CommandOutcome.Refused(CommandCompletionStore.REASON_SUPERSEDED), outcome)
    }

    @Test
    fun `editor creation failure still applies a new unlock`() {
        val prefs = Mockito.mock(SharedPreferences::class.java)
        val broken = Mockito.mock(Context::class.java)
        Mockito.`when`(broken.getSharedPreferences(Mockito.anyString(), Mockito.anyInt())).thenReturn(prefs)
        Mockito.`when`(prefs.edit()).thenThrow(IllegalStateException("editor unavailable"))
        var runs = 0

        val outcome = CommandCompletionStore.execute(broken, "unlock", "unlock-editor", action = {
            runs += 1
            CommandOutcome.Applied()
        })

        assertTrue(outcome is CommandOutcome.Applied)
        assertEquals(1, runs)
    }

    @Test
    fun `preference write failure still applies a new unlock`() {
        val editor = Mockito.mock(SharedPreferences.Editor::class.java)
        val prefs = Mockito.mock(SharedPreferences::class.java)
        val broken = Mockito.mock(Context::class.java)
        Mockito.`when`(broken.getSharedPreferences(Mockito.anyString(), Mockito.anyInt())).thenReturn(prefs)
        Mockito.`when`(prefs.edit()).thenReturn(editor)
        Mockito.`when`(editor.putLong(Mockito.anyString(), Mockito.anyLong()))
            .thenThrow(IllegalStateException("write unavailable"))
        var runs = 0

        val outcome = CommandCompletionStore.execute(broken, "unlock", "unlock-put", action = {
            runs += 1
            CommandOutcome.Applied()
        })

        assertTrue(outcome is CommandOutcome.Applied)
        assertEquals(1, runs)
    }

    @Test
    fun `real poller restart keeps newer Lock above old Unlock and Resume`() {
        val acks = mutableListOf<Pair<String, CommandAckDto>>()
        val oldUnlock = command("unlock", "unlock-old", 1_000L)
        val newerLock = command("lock", "lock-after-unlock", 2_000L)
        poll(listOf(oldUnlock, newerLock), acks, lostAckIds = setOf(oldUnlock.id))
        assertEquals(LockActivity.MODE_LOCKED, LockState.mode(context))

        poll(listOf(oldUnlock), acks)

        assertEquals(LockActivity.MODE_LOCKED, LockState.mode(context))
        assertSuperseded(acks, oldUnlock.id)
        poll(listOf(command("unlock", "unlock-new", 3_000L)), acks)
        assertEquals(LockState.MODE_NONE, LockState.mode(context))

        val oldResume = command("resume", "resume-old", 4_000L)
        val lockAfterResume = command("lock", "lock-after-resume", 5_000L)
        poll(listOf(oldResume, lockAfterResume), acks, lostAckIds = setOf(oldResume.id))
        assertEquals(LockActivity.MODE_LOCKED, LockState.mode(context))

        poll(listOf(oldResume), acks)

        assertEquals(LockActivity.MODE_LOCKED, LockState.mode(context))
        assertSuperseded(acks, oldResume.id)
        poll(listOf(command("unlock", "unlock-after-resume", 6_000L)), acks)
        assertEquals(LockState.MODE_NONE, LockState.mode(context))
    }

    @Test
    fun `real poller restart confirms old Lock after parent PIN Unlock without relocking`() {
        val acks = mutableListOf<Pair<String, CommandAckDto>>()
        val oldLock = command("lock", "lock-before-pin", 1_000L)
        poll(listOf(oldLock), acks, lostAckIds = setOf(oldLock.id))
        assertEquals(LockActivity.MODE_LOCKED, LockState.mode(context))
        LockState.clear(context)

        poll(listOf(oldLock), acks)

        assertEquals(LockState.MODE_NONE, LockState.mode(context))
        assertAlreadyApplied(acks, oldLock.id)
    }

    @Test
    fun `real poller ends bedtime with Unlock and Resume in either order`() {
        for (unlockFirst in listOf(true, false)) {
            CommandCompletionStore.clear(context)
            LockState.set(context, LockActivity.MODE_BEDTIME)
            val acks = mutableListOf<Pair<String, CommandAckDto>>()
            val unlock = command("unlock", "unlock-end-$unlockFirst", if (unlockFirst) 1_000L else 2_000L)
            val resume = command("resume", "resume-end-$unlockFirst", if (unlockFirst) 2_000L else 1_000L)
            val commands = if (unlockFirst) listOf(unlock, resume) else listOf(resume, unlock)

            poll(commands, acks, protectionEnded = true)

            assertEquals("unlockFirst=$unlockFirst", LockState.MODE_NONE, LockState.mode(context))
            assertEquals("unlockFirst=$unlockFirst", 2, acks.count { it.second.status == "ok" })
        }
    }

    @Test
    fun `real 428 release accepts fresh Unlock with absent or equal time after restart`() {
        val acks = mutableListOf<Pair<String, CommandAckDto>>()
        poll(listOf(command("lock", "lock-before-release", 2_000L)), acks)
        val untimedUnlock = DeviceCommandDto(id = "unlock-release-untimed", type = "unlock")

        poll(listOf(untimedUnlock), acks, releaseResponse = true)
        assertEquals(LockState.MODE_NONE, LockState.mode(context))
        poll(listOf(untimedUnlock), acks, releaseResponse = true)

        assertEquals(LockState.MODE_NONE, LockState.mode(context))
        assertAlreadyApplied(acks, untimedUnlock.id)
        CommandCompletionStore.clear(context)
        poll(listOf(command("lock", "lock-equal-release", 1_000L)), acks)
        val equalUnlock = command("unlock", "unlock-release-equal", 1_000L)
        poll(listOf(equalUnlock), acks, releaseResponse = true)
        assertEquals(LockState.MODE_NONE, LockState.mode(context))
    }

    @Test
    fun `cleanup wins against an in-flight command and leaves no receipt`() {
        val actionStarted = CountDownLatch(1)
        val finishAction = CountDownLatch(1)
        val cleanupStarted = CountDownLatch(1)
        val cleanupReturned = CountDownLatch(1)
        val pool = Executors.newFixedThreadPool(2)
        try {
            val executing = pool.submit<CommandOutcome> {
                CommandCompletionStore.execute(context, "unlock", "unlock-during-clear", action = {
                    actionStarted.countDown()
                    finishAction.await(5, TimeUnit.SECONDS)
                    CommandOutcome.Applied()
                })
            }
            check(actionStarted.await(5, TimeUnit.SECONDS))
            val cleaning = pool.submit {
                cleanupStarted.countDown()
                CommandCompletionStore.clear(context)
                cleanupReturned.countDown()
            }
            check(cleanupStarted.await(5, TimeUnit.SECONDS))
            cleanupReturned.await(1, TimeUnit.SECONDS)
            finishAction.countDown()

            assertTrue(executing.get(5, TimeUnit.SECONDS) is CommandOutcome.Applied)
            cleaning.get(5, TimeUnit.SECONDS)
            val prefs = context.getSharedPreferences("osra_command_completion", Context.MODE_PRIVATE)
            assertTrue("receipt survived cleanup: ${prefs.all}", prefs.all.isEmpty())
        } finally {
            finishAction.countDown()
            pool.shutdownNow()
        }
    }

    @Test
    fun `poller keeps the original scope when pairing changes during Lock`() {
        val acks = mutableListOf<Pair<String, CommandAckDto>>()
        var deviceId = "device-1"
        var generation = "generation-1"

        poll(
            listOf(command("lock", "lock-scope-change", 1_000L)),
            acks,
            configure = { dispatcher, settings ->
                Mockito.`when`(settings.deviceIdSync()).thenAnswer { deviceId }
                Mockito.`when`(settings.pairingGenerationSync()).thenAnswer { generation }
                dispatcher.beforeLockState = {
                    deviceId = "device-new"
                    generation = "generation-new"
                }
            },
        )

        assertEquals(LockState.MODE_NONE, LockState.mode(context))
    }

    @Test
    fun `old Unlock is refused before it can open a new pairing Lock`() {
        val deviceAdmin = Mockito.mock(DeviceAdminManager::class.java)
        val dispatcher = dispatcherForIdentity({ "device-new" }, { "generation-new" }, deviceAdmin)
        LockState.set(context, LockActivity.MODE_LOCKED)

        val status = runBlocking {
            dispatcher.dispatchAndAck(
                "unlock",
                emptyMap(),
                "unlock-old-pairing",
                issuedAtIso = "1970-01-01T00:00:01Z",
                expectedDeviceId = "device-old",
                expectedGeneration = "generation-old",
            )
        }

        assertEquals(LockActivity.MODE_LOCKED, LockState.mode(context))
        assertEquals(
            CommandCompletionStore.REASON_SUPERSEDED,
            (status as CommandDispatcher.DispatchAckStatus.AckPending).ack.detail?.get("reason"),
        )
    }

    @Test
    fun `old Lock is refused before it can replace a new pairing Lock`() {
        val deviceAdmin = Mockito.mock(DeviceAdminManager::class.java)
        val dispatcher = dispatcherForIdentity({ "device-new" }, { "generation-new" }, deviceAdmin)
        LockState.set(context, LockActivity.MODE_LOCKED)

        val status = runBlocking {
            dispatcher.dispatchAndAck(
                "lock",
                emptyMap(),
                "lock-old-pairing",
                issuedAtIso = "1970-01-01T00:00:01Z",
                expectedDeviceId = "device-old",
                expectedGeneration = "generation-old",
            )
        }

        assertEquals(LockActivity.MODE_LOCKED, LockState.mode(context))
        Mockito.verify(deviceAdmin, Mockito.never()).lockNow()
        assertEquals(
            CommandCompletionStore.REASON_SUPERSEDED,
            (status as CommandDispatcher.DispatchAckStatus.AckPending).ack.detail?.get("reason"),
        )
    }

    @Test
    fun `newer Resume arrives first and older Unlock is refused with protection still open`() {
        CommandCompletionStore.clear(context)
        LockState.set(context, LockActivity.MODE_BEDTIME)
        val acks = mutableListOf<Pair<String, CommandAckDto>>()
        val olderUnlock = command("unlock", "unlock-older-than-resume", 1_000L)
        val newerResume = command("resume", "resume-newer-first", 2_000L)

        poll(listOf(newerResume, olderUnlock), acks, protectionEnded = true)

        assertEquals(LockState.MODE_NONE, LockState.mode(context))
        assertSuperseded(acks, olderUnlock.id)
        assertEquals(1, acks.count { it.second.status == "ok" })
    }

    @Test
    fun `old Lock is taken back when unpairing finishes while its action waits`() {
        var deviceId: String? = "device-old"
        var generation: String? = "generation-old"
        val deviceAdmin = Mockito.mock(DeviceAdminManager::class.java)
        val dispatcher = dispatcherForIdentity({ deviceId }, { generation }, deviceAdmin)
        val actionStarted = CountDownLatch(1)
        val finishAction = CountDownLatch(1)
        Mockito.`when`(deviceAdmin.lockNow()).thenAnswer {
            actionStarted.countDown()
            finishAction.await(5, TimeUnit.SECONDS)
            true
        }
        val pool = Executors.newSingleThreadExecutor()
        try {
            val executing = pool.submit<CommandDispatcher.DispatchAckStatus> {
                runBlocking {
                    dispatcher.dispatchAndAck("lock", emptyMap(), "lock-during-unpair", issuedAtIso = "1970-01-01T00:00:01Z")
                }
            }
            check(actionStarted.await(5, TimeUnit.SECONDS))
            CommandCompletionStore.clear(context)
            deviceId = null
            generation = null
            finishAction.countDown()

            executing.get(5, TimeUnit.SECONDS)

            assertEquals(LockState.MODE_NONE, LockState.mode(context))
        } finally {
            finishAction.countDown()
            pool.shutdownNow()
        }
    }

    @Test
    fun `old Lock is taken back before a new pairing Lock runs`() {
        var deviceId: String? = "device-old"
        var generation: String? = "generation-old"
        val deviceAdmin = Mockito.mock(DeviceAdminManager::class.java)
        val dispatcher = dispatcherForIdentity({ deviceId }, { generation }, deviceAdmin)
        val actionStarted = CountDownLatch(1)
        val finishAction = CountDownLatch(1)
        Mockito.`when`(deviceAdmin.lockNow()).thenAnswer {
            actionStarted.countDown()
            finishAction.await(5, TimeUnit.SECONDS)
            true
        }
        val pool = Executors.newSingleThreadExecutor()
        try {
            val executing = pool.submit<CommandDispatcher.DispatchAckStatus> {
                runBlocking {
                    dispatcher.dispatchAndAck("lock", emptyMap(), "lock-old-pairing", issuedAtIso = "1970-01-01T00:00:01Z")
                }
            }
            check(actionStarted.await(5, TimeUnit.SECONDS))
            CommandCompletionStore.clear(context)
            deviceId = "device-new"
            generation = "generation-new"
            finishAction.countDown()
            executing.get(5, TimeUnit.SECONDS)
            assertEquals(LockState.MODE_NONE, LockState.mode(context))

            val newAdmin = Mockito.mock(DeviceAdminManager::class.java)
            Mockito.`when`(newAdmin.lockNow()).thenReturn(true)
            val newDispatcher = dispatcherForIdentity({ deviceId }, { generation }, newAdmin)
            runBlocking {
                newDispatcher.dispatchAndAck("lock", emptyMap(), "lock-new-pairing", issuedAtIso = "1970-01-01T00:00:02Z")
            }

            assertEquals(LockActivity.MODE_LOCKED, LockState.mode(context))
        } finally {
            finishAction.countDown()
            pool.shutdownNow()
        }
    }

    @Test
    fun `real unlink clears a Lock that lands between its first clear and pairing cleanup`() {
        var deviceId: String? = "device-old"
        var generation: String? = "generation-old"
        val deviceAdmin = Mockito.mock(DeviceAdminManager::class.java)
        val dispatcher = dispatcherForIdentity({ deviceId }, { generation }, deviceAdmin)
        val unlinker = unlinkerForIdentity({ deviceId }, { generation }, deviceAdmin)
        val actionStarted = CountDownLatch(1)
        val finishAction = CountDownLatch(1)
        val gapStarted = CountDownLatch(1)
        val finishUnlink = CountDownLatch(1)
        dispatcher.beforeLockState = {
            actionStarted.countDown()
            finishAction.await(5, TimeUnit.SECONDS)
        }
        Mockito.`when`(deviceAdmin.lockNow()).thenReturn(true)
        var clearCount = 0
        unlinker.afterClearLock = {
            clearCount += 1
            gapStarted.countDown()
            finishUnlink.await(5, TimeUnit.SECONDS)
        }
        val pool = Executors.newFixedThreadPool(2)
        try {
            val executing = pool.submit<CommandDispatcher.DispatchAckStatus> {
                runBlocking {
                    dispatcher.dispatchAndAck("lock", emptyMap(), "lock-in-unlink-gap", issuedAtIso = "1970-01-01T00:00:01Z")
                }
            }
            val unlinking = pool.submit { runBlocking { unlinker.unlink() } }
            check(actionStarted.await(5, TimeUnit.SECONDS))
            check(gapStarted.await(5, TimeUnit.SECONDS))
            finishAction.countDown()
            executing.get(5, TimeUnit.SECONDS)
            deviceId = null
            generation = null
            finishUnlink.countDown()
            unlinking.get(5, TimeUnit.SECONDS)

            assertEquals(2, clearCount)
            assertEquals(LockState.MODE_NONE, LockState.mode(context))
            val prefs = context.getSharedPreferences("osra_command_completion", Context.MODE_PRIVATE)
            assertTrue(prefs.all.isEmpty())
        } finally {
            finishAction.countDown()
            finishUnlink.countDown()
            pool.shutdownNow()
        }
    }

    @Test
    fun `real unlink clears before a new pairing Lock runs`() {
        var deviceId: String? = "device-old"
        var generation: String? = "generation-old"
        val deviceAdmin = Mockito.mock(DeviceAdminManager::class.java)
        val dispatcher = dispatcherForIdentity({ deviceId }, { generation }, deviceAdmin)
        val unlinker = unlinkerForIdentity({ deviceId }, { generation }, deviceAdmin)
        val actionStarted = CountDownLatch(1)
        val finishAction = CountDownLatch(1)
        val gapStarted = CountDownLatch(1)
        val finishUnlink = CountDownLatch(1)
        dispatcher.beforeLockState = {
            actionStarted.countDown()
            finishAction.await(5, TimeUnit.SECONDS)
        }
        Mockito.`when`(deviceAdmin.lockNow()).thenReturn(true)
        var clearCount = 0
        unlinker.afterClearLock = {
            clearCount += 1
            gapStarted.countDown()
            finishUnlink.await(5, TimeUnit.SECONDS)
        }
        val pool = Executors.newFixedThreadPool(2)
        try {
            val executing = pool.submit<CommandDispatcher.DispatchAckStatus> {
                runBlocking {
                    dispatcher.dispatchAndAck("lock", emptyMap(), "lock-before-repair", issuedAtIso = "1970-01-01T00:00:01Z")
                }
            }
            val unlinking = pool.submit { runBlocking { unlinker.unlink() } }
            check(actionStarted.await(5, TimeUnit.SECONDS))
            check(gapStarted.await(5, TimeUnit.SECONDS))
            finishAction.countDown()
            executing.get(5, TimeUnit.SECONDS)
            deviceId = null
            generation = null
            finishUnlink.countDown()
            unlinking.get(5, TimeUnit.SECONDS)
            assertEquals(2, clearCount)
            assertEquals(LockState.MODE_NONE, LockState.mode(context))

            deviceId = "device-new"
            generation = "generation-new"
            val newAdmin = Mockito.mock(DeviceAdminManager::class.java)
            Mockito.`when`(newAdmin.lockNow()).thenReturn(true)
            val newDispatcher = dispatcherForIdentity({ deviceId }, { generation }, newAdmin)
            runBlocking {
                newDispatcher.dispatchAndAck("lock", emptyMap(), "lock-after-repair", issuedAtIso = "1970-01-01T00:00:02Z")
            }

            assertEquals(LockActivity.MODE_LOCKED, LockState.mode(context))
        } finally {
            finishAction.countDown()
            finishUnlink.countDown()
            pool.shutdownNow()
        }
    }

    private fun unlinkerForIdentity(
        deviceId: () -> String?,
        generation: () -> String?,
        deviceAdmin: DeviceAdminManager,
    ): DeviceUnlinker {
        val settings = Mockito.mock(AgentSettings::class.java)
        runBlocking {
            Mockito.`when`(settings.deviceId()).thenAnswer { deviceId() }
            Mockito.`when`(settings.clearPairing()).thenAnswer {
                CommandCompletionStore.clear(context)
                Unit
            }
            Mockito.`when`(settings.removalNoticeDue()).thenReturn(false)
        }
        Mockito.`when`(settings.deviceIdSync()).thenAnswer { deviceId() }
        Mockito.`when`(settings.pairingGenerationSync()).thenAnswer { generation() }
        Mockito.`when`(deviceAdmin.isAdminActive()).thenReturn(false)
        return DeviceUnlinker(
            context,
            settings,
            Mockito.mock(RuleRepository::class.java),
            deviceAdmin,
            Mockito.mock(ParentPinStore::class.java),
        )
    }

    private fun dispatcherForIdentity(
        deviceId: () -> String?,
        generation: () -> String?,
        deviceAdmin: DeviceAdminManager,
    ): CommandDispatcher {
        val api = Mockito.mock(ApiService::class.java) { Unit }
        val settings = Mockito.mock(AgentSettings::class.java)
        val rules = Mockito.mock(RuleRepository::class.java)
        val consent = Mockito.mock(ConsentState::class.java)
        runBlocking {
            Mockito.`when`(settings.deviceId()).thenAnswer { deviceId() }
            Mockito.`when`(settings.isSignAndUploadAllowed()).thenAnswer { deviceId() != null }
        }
        Mockito.`when`(settings.deviceIdSync()).thenAnswer { deviceId() }
        Mockito.`when`(settings.pairingGenerationSync()).thenAnswer { generation() }
        Mockito.`when`(consent.protectionEnd()).thenReturn(null)
        return CommandDispatcher(
            context,
            rules,
            Mockito.mock(android.app.admin.DevicePolicyManager::class.java),
            consent,
            deviceAdmin,
            api,
            settings,
            Mockito.mock(ParentPinStore::class.java),
            Mockito.mock(PositionUploads::class.java),
        )
    }

    private fun command(type: String, id: String, issuedAtMs: Long): DeviceCommandDto = DeviceCommandDto(
        id = id,
        type = type,
        ts = java.time.Instant.ofEpochMilli(issuedAtMs).toString(),
    )

    private fun assertSuperseded(acks: List<Pair<String, CommandAckDto>>, id: String) {
        val ack = acks.last { it.first == id }
        assertEquals("failed", ack.second.status)
        assertEquals(CommandCompletionStore.REASON_SUPERSEDED, ack.second.detail?.get("reason"))
    }

    private fun assertAlreadyApplied(acks: List<Pair<String, CommandAckDto>>, id: String) {
        val ack = acks.last { it.first == id }
        assertEquals(acks.joinToString { "${it.first}:${it.second.status}:${it.second.detail}" }, "ok", ack.second.status)
        assertEquals("true", ack.second.detail?.get(CommandCompletionStore.DETAIL_ALREADY_APPLIED))
    }

    private fun poll(
        commands: List<DeviceCommandDto>,
        acks: MutableList<Pair<String, CommandAckDto>>,
        lostAckIds: Set<String> = emptySet(),
        protectionEnded: Boolean = false,
        releaseResponse: Boolean = false,
        configure: (CommandDispatcher, AgentSettings) -> Unit = { _, _ -> },
    ) = runBlocking {
        val api = Mockito.mock(ApiService::class.java) { invocation ->
            when (invocation.method.name) {
                "getCommandsWithCadence" -> if (releaseResponse) {
                    Response.error<List<DeviceCommandDto>>(
                        428,
                        okhttp3.ResponseBody.create(null, "{}"),
                    )
                } else {
                    Response.success(commands)
                }
                "ackCommand" -> {
                    val id = invocation.getArgument<String>(1)
                    val ack = invocation.getArgument<CommandAckDto>(2)
                    acks += id to ack
                    if (id in lostAckIds) throw IOException("ack lost")
                    Unit
                }
                "postActivityEvents" -> Unit
                else -> Mockito.RETURNS_DEFAULTS.answer(invocation)
            }
        }
        val settings = Mockito.mock(AgentSettings::class.java)
        val rules = Mockito.mock(RuleRepository::class.java)
        val consent = Mockito.mock(ConsentState::class.java)
        val deviceAdmin = Mockito.mock(DeviceAdminManager::class.java)
        val unlinkPolicy = Mockito.mock(UnlinkPolicy::class.java)
        val unlinker = Mockito.mock(DeviceUnlinker::class.java)
        Mockito.`when`(settings.isSignAndUploadAllowed()).thenReturn(true)
        Mockito.`when`(settings.deviceId()).thenReturn("device-1")
        Mockito.`when`(settings.deviceIdSync()).thenReturn("device-1")
        Mockito.`when`(settings.pairingGenerationSync()).thenReturn("generation-1")
        Mockito.`when`(settings.pushToken()).thenReturn("push-token")
        Mockito.`when`(settings.uploadedPushToken()).thenReturn("push-token")
        Mockito.`when`(consent.isPaused()).thenReturn(protectionEnded || releaseResponse)
        Mockito.`when`(consent.protectionEnd()).thenReturn(
            if (protectionEnded || releaseResponse) ProtectionEnd.Kind.FINAL else null,
        )
        if (releaseResponse) {
            Mockito.`when`(consent.onReadRefused(Mockito.eq(428), Mockito.any()))
                .thenReturn(ProtectionEnd.Answer(ProtectionEnd.Kind.FINAL, commands))
        }
        Mockito.`when`(rules.refresh()).thenReturn(null)
        Mockito.`when`(deviceAdmin.lockNow()).thenReturn(true)
        val dispatcher = CommandDispatcher(
            context,
            rules,
            Mockito.mock(android.app.admin.DevicePolicyManager::class.java),
            consent,
            deviceAdmin,
            api,
            settings,
            Mockito.mock(ParentPinStore::class.java),
            Mockito.mock(PositionUploads::class.java),
        )
        configure(dispatcher, settings)
        val poller = CommandPoller(context, api, settings, dispatcher, unlinkPolicy, unlinker, consent, rules)

        val result = runCatching { poller.pollOnce() }
        if (releaseResponse) {
            assertEquals(428, (result.exceptionOrNull() as? retrofit2.HttpException)?.code())
        } else {
            result.getOrThrow()
        }
    }

    @Test
    fun `dispatcher memory wraps Lock Unlock and Resume and pairing cleanup clears it`() {
        val dispatcher = sourceFile("app/src/main/java/com/familyshield/agent/commands/CommandDispatcher.kt")
        val settings = sourceFile("app/src/main/java/com/familyshield/agent/data/AgentSettings.kt")
        val body = dispatcher.substringAfter("private fun executeCommand").substringBefore("private fun runHandler")

        assertEquals("superseded_by_newer_command", CommandCompletionStore.REASON_SUPERSEDED)
        assertTrue(body.contains("if (type == \"lock\" || type == \"unlock\" || type == \"resume\")"))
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
