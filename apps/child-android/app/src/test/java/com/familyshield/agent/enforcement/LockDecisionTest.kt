package com.familyshield.agent.enforcement

import android.app.Application
import android.content.Context
import com.familyshield.agent.commands.CommandDispatcher
import com.familyshield.agent.commands.CommandOutcome
import com.familyshield.agent.commands.CommandPoller
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.DeviceUnlinker
import com.familyshield.agent.network.UnlinkPolicy
import com.familyshield.agent.network.dto.DeviceCommandDto
import com.familyshield.agent.services.LocationService
import com.familyshield.agent.services.PositionUploads
import java.io.File
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.runBlocking
import okhttp3.Headers
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import retrofit2.Response

/**
 * #287 (osra-security#287) Android part (b): the parent's current Lock decision on the phone, from the poll answer's
 * `X-Lock-Decision` header (server part (a), draft #2615). Design 8249285286, lead 8249331435, Ahmed 8247687361 and
 * 8249529190, Codex 8249694355 and 8249668239, Ahmed 8249863118.
 *
 * Mutants, one per row:
 * - an older or equal revision applied -> [an older or equal revision changes nothing].
 * - `locked` raising a lock on its own -> [a newer locked only moves the revision], [after the end of protection an
 *   old locked answer never locks again].
 * - an answer older than the stored Lock lifting it -> [older unlock than the Lock's server time].
 * - a Lock with no server time opened by an old answer -> [a Lock stored before the update has no server time].
 * - the revision moving backwards -> [revision never moves backwards].
 * - a missing/malformed header changing anything -> [missing or malformed answer], [parse reads the wire header
 *   strictly].
 * - a fragment match, duplicate key, non-integral number or decidedAt != revision accepted -> [parse reads the wire
 *   header strictly].
 * - a revision far ahead of the answer's own server time accepted -> [a revision more than five minutes ahead of
 *   the answer's own server time is malformed] and the applier row.
 * - storing the number before the lift, or swallowing a failed lift -> [a failed lift records nothing and the
 *   identical answer retries].
 * - comparing and lifting outside the lock every Lock write takes -> [a Lock arriving between the comparison and
 *   the lift waits and stays].
 * - a delayed answer for the old pairing applied or clearing the new store -> [a delayed answer for the old pairing
 *   neither applies nor clears the new pairing's store].
 * - the lift suppressing bedtime or doing nothing after it -> [reconnect during bedtime] and the wiring row.
 * - either real poll caller missing the decision step -> [CommandPoller pollOnce ...] and [LocationService
 *   pollCommandsOnce ...] (the shared step is an argument of runPollAfterResponse; dropping the hook fails these).
 * - the 428 path swallowed -> [a 428 answer still throws and applies no decision].
 * - the local-end watermark (no caller on Android; Ahmed 8249863118) back -> wiring row.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class LockDecisionTest {

    private val context: Context get() = RuntimeEnvironment.getApplication()

    private val isoMillis: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(ZoneOffset.UTC)

    private fun iso(ms: Long): String = isoMillis.format(Instant.ofEpochMilli(ms))

    private fun header(state: String, revision: Long, decidedAt: String = iso(revision)) =
        """{"state":"$state","revision":$revision,"decidedAt":"$decidedAt"}"""

    private fun unlocked(revision: Long) = ParentLockDecision(ParentLockDecision.STATE_UNLOCKED, revision)
    private fun locked(revision: Long) = ParentLockDecision(ParentLockDecision.STATE_LOCKED, revision)

    private fun responseWith(headers: Headers): Response<List<DeviceCommandDto>> =
        Response.success(emptyList(), headers)

    @Test
    fun `parse reads the wire header strictly and treats anything else as unknown`() {
        val t = 1_767_163_200_123L
        assertEquals(unlocked(t), LockDecisionPolicy.parse(header("unlocked", t)))
        assertEquals(locked(1L), LockDecisionPolicy.parse("""{"revision":1,"state":"locked","decidedAt":"1970-01-01T00:00:00.001Z"}"""))
        // Escaped key letters decode to the same field (standard JSON escapes only).
        assertEquals(locked(42L), LockDecisionPolicy.parse("""{"state":"\u006cocked","revision":42,"decidedAt":"${iso(42)}"}"""))
        val mismatch = iso(t + 1)
        for (bad in listOf(
            null, "", "  ", "not json", "[]", "{}",
            """{"state":"open","revision":$t,"decidedAt":"${iso(t)}"}""",
            """{"state":"locked","revision":$t}""",
            """{"state":"locked","revision":0,"decidedAt":"1970-01-01T00:00:00.000Z"}""",
            """{"state":"locked","revision":-3,"decidedAt":"1969-12-31T23:59:59.997Z"}""",
            """{"state":"locked","revision":"$t","decidedAt":"${iso(t)}"}""",
            """{"revision":$t,"decidedAt":"${iso(t)}"}""",
            """{"state":"locked","revision":$t,"decidedAt":"${iso(t)}""",
            // non-integral and exponent forms
            """{"state":"locked","revision":5.0,"decidedAt":"${iso(5)}"}""",
            """{"state":"locked","revision":5e3,"decidedAt":"${iso(5)}"}""",
            // a fragment or lookalike inside another object is not the header
            """{"x":{"state":"locked","revision":$t,"decidedAt":"${iso(t)}"}}""",
            """{"state":"locked","revision":$t,"decidedAt":"${iso(t)}"} trailing""",
            // decidedAt must be the revision instant, in the server's UTC ISO format
            """{"state":"locked","revision":$t,"decidedAt":"$mismatch"}""",
            """{"state":"locked","revision":$t,"decidedAt":"2026-12-31T07:40:00+00:00"}""",
            """{"state":"locked","revision":$t,"decidedAt":"2026-13-31T07:40:00.123Z"}""",
            // duplicate keys
            """{"state":"locked","state":"unlocked","revision":$t,"decidedAt":"${iso(t)}"}""",
            """{"state":"locked","revision":$t,"revision":$t,"decidedAt":"${iso(t)}"}""",
            // above the largest exactly representable integer
            """{"state":"locked","revision":${LockDecisionPolicy.MAX_SAFE_REVISION + 1},"decidedAt":"${iso(42)}"}""",
            // not JSON escapes
            """{"state":"loc\ked","revision":$t,"decidedAt":"${iso(t)}"}""",
        )) assertNull("must be unknown: $bad", LockDecisionPolicy.parse(bad))
    }

    @Test
    fun `a revision more than five minutes ahead of the answer's own server time is malformed`() {
        val t = 2_000_000_000_000L
        val good = header("unlocked", t)
        assertEquals(unlocked(t), LockDecisionPolicy.parse(good, serverTimeMs = t - LockDecisionPolicy.MAX_FUTURE_SKEW_MS))
        assertNull(
            "more than five minutes ahead of the answer's own Date",
            LockDecisionPolicy.parse(good, serverTimeMs = t - LockDecisionPolicy.MAX_FUTURE_SKEW_MS - 1),
        )
        // The server's Date behind the revision by a little (normal clock drift) is fine.
        assertEquals(unlocked(t), LockDecisionPolicy.parse(good, serverTimeMs = t - 60_000))
        // No readable Date: the skew check cannot run, the strict decode still does.
        assertEquals(unlocked(t), LockDecisionPolicy.parse(good, serverTimeMs = null))
    }

    @Test
    fun `an older or equal revision changes nothing`() {
        val lockTime = 2_000L
        assertEquals(LockDecisionAction.IGNORE, LockDecisionPolicy.decide(5_000, unlocked(4_999), LockActivity.MODE_LOCKED, lockTime))
        assertEquals(LockDecisionAction.IGNORE, LockDecisionPolicy.decide(5_000, unlocked(5_000), LockActivity.MODE_LOCKED, lockTime))
        assertEquals(LockDecisionAction.IGNORE, LockDecisionPolicy.decide(5_000, locked(5_000), LockState.MODE_NONE, null))
    }

    @Test
    fun `a newer locked only moves the revision - it never locks on its own`() {
        assertEquals(
            "never locks on its own: no manual Lock stored",
            LockDecisionAction.RECORD_ONLY,
            LockDecisionPolicy.decide(storedRevision = 0, decision = locked(1_000), lockMode = LockState.MODE_NONE, lockIssuedAtMs = null),
        )
        assertEquals(
            "and it does not raise anything over bedtime either",
            LockDecisionAction.RECORD_ONLY,
            LockDecisionPolicy.decide(storedRevision = 0, decision = locked(1_000), lockMode = LockActivity.MODE_BEDTIME, lockIssuedAtMs = null),
        )
    }

    @Test
    fun `lifted after 25 hours offline - the first answer opens the phone`() {
        val lockTime = 10_000L
        val twentyFiveHours = 25L * 60 * 60 * 1000
        assertEquals(
            LockDecisionAction.LIFT_MANUAL_LOCK,
            LockDecisionPolicy.decide(storedRevision = 0, decision = unlocked(lockTime + twentyFiveHours), lockMode = LockActivity.MODE_LOCKED, lockIssuedAtMs = lockTime),
        )
        // A stored Lock represented only by its own time: equal is not newer, one ms later opens.
        assertEquals(LockDecisionAction.RECORD_ONLY, LockDecisionPolicy.decide(0, unlocked(lockTime), LockActivity.MODE_LOCKED, lockTime))
        assertEquals(LockDecisionAction.LIFT_MANUAL_LOCK, LockDecisionPolicy.decide(0, unlocked(lockTime + 1), LockActivity.MODE_LOCKED, lockTime))
    }

    @Test
    fun `older unlock than the Lock's server time does not open the phone`() {
        assertEquals(
            "an old answer (revision before the Lock's own server time) never opens it",
            LockDecisionAction.RECORD_ONLY,
            LockDecisionPolicy.decide(storedRevision = 0, decision = unlocked(1_999), lockMode = LockActivity.MODE_LOCKED, lockIssuedAtMs = 2_000),
        )
        assertEquals(
            "nor does an answer equal to the Lock's time",
            LockDecisionAction.RECORD_ONLY,
            LockDecisionPolicy.decide(storedRevision = 0, decision = unlocked(2_000), lockMode = LockActivity.MODE_LOCKED, lockIssuedAtMs = 2_000),
        )
        assertEquals(
            "no manual Lock: nothing to lift",
            LockDecisionAction.RECORD_ONLY,
            LockDecisionPolicy.decide(storedRevision = 0, decision = unlocked(9_000), lockMode = LockState.MODE_NONE, lockIssuedAtMs = null),
        )
    }

    @Test
    fun `a Lock stored before the update has no server time - an old answer never opens it, a fresh parent Unlock does`() {
        LockDecisionStore.clear(context)
        LockState.set(context, LockActivity.MODE_LOCKED)
        var lifted = false
        val action = LockDecisionApplier.onPollAnswer(
            context, "dev-1", header("unlocked", 9_999),
            serverTimeMs = 10_000,
            liftManualLock = { lifted = true; LockState.clear(context) },
            onLifted = { },
        )
        assertEquals(LockDecisionAction.RECORD_ONLY, action)
        assertFalse("the old answer opened nothing", lifted)
        assertEquals("the Lock stays as it is", LockActivity.MODE_LOCKED, LockState.mode(context))
        // A fresh parent Unlock (the command path) clears it as today.
        LockState.clear(context)
        assertEquals(LockState.MODE_NONE, LockState.mode(context))
    }

    @Test
    fun `revision never moves backwards`() {
        LockDecisionStore.clear(context)
        LockState.set(context, LockState.MODE_NONE)
        assertEquals(LockDecisionAction.RECORD_ONLY, LockDecisionApplier.onPollAnswer(context, "dev-1", header("locked", 5_000), liftManualLock = { }, onLifted = { }))
        assertEquals(5_000L, LockDecisionStore.load(context, "dev-1").revision)
        var lifts = 0
        assertEquals(LockDecisionAction.IGNORE, LockDecisionApplier.onPollAnswer(context, "dev-1", header("unlocked", 4_999), liftManualLock = { lifts++ }, onLifted = { }))
        assertEquals(0, lifts)
        assertEquals(LockDecisionAction.RECORD_ONLY, LockDecisionApplier.onPollAnswer(context, "dev-1", header("unlocked", 5_001), liftManualLock = { lifts++ }, onLifted = { }))
        assertEquals(5_001L, LockDecisionStore.load(context, "dev-1").revision)
        assertEquals(ParentLockDecision.STATE_UNLOCKED, LockDecisionStore.load(context, "dev-1").state)
        // Equal again: ignored, no lift attempted even with a manual Lock in place.
        LockState.set(context, LockActivity.MODE_LOCKED, issuedAtMs = 1_000)
        assertEquals(LockDecisionAction.IGNORE, LockDecisionApplier.onPollAnswer(context, "dev-1", header("unlocked", 5_001), liftManualLock = { lifts++ }, onLifted = { }))
        assertEquals(0, lifts)
    }

    @Test
    fun `a failed lift records nothing and the identical answer retries`() {
        LockDecisionStore.clear(context)
        val lockAt = 1_000L
        val answer = header("unlocked", 6_000)
        LockState.set(context, LockActivity.MODE_LOCKED, issuedAtMs = lockAt)

        // The lift throws: nothing is recorded, the Lock stays.
        assertEquals(
            LockDecisionAction.IGNORE,
            LockDecisionApplier.onPollAnswer(context, "dev-1", answer, liftManualLock = { throw IllegalStateException("clear failed") }, onLifted = { }),
        )
        assertEquals("nothing recorded after a failed lift", 0L, LockDecisionStore.load(context, "dev-1").revision)
        assertEquals(LockActivity.MODE_LOCKED, LockState.mode(context))

        // The lift does not take the manual Lock away either: still nothing recorded.
        assertEquals(
            LockDecisionAction.IGNORE,
            LockDecisionApplier.onPollAnswer(context, "dev-1", answer, liftManualLock = { }, onLifted = { }),
        )
        assertEquals(0L, LockDecisionStore.load(context, "dev-1").revision)

        // The identical answer arriving again retries (it was not recorded as seen) and now succeeds.
        var notices = 0
        assertEquals(
            LockDecisionAction.LIFT_MANUAL_LOCK,
            LockDecisionApplier.onPollAnswer(context, "dev-1", answer, liftManualLock = { LockState.clear(context) }, onLifted = { notices++ }),
        )
        assertEquals(1, notices)
        assertEquals(LockState.MODE_NONE, LockState.mode(context))
        assertEquals(6_000L, LockDecisionStore.load(context, "dev-1").revision)

        // Seen now: the same answer a third time is ignored and does not lift again.
        assertEquals(
            LockDecisionAction.IGNORE,
            LockDecisionApplier.onPollAnswer(context, "dev-1", answer, liftManualLock = { notices++ }, onLifted = { notices++ }),
        )
        assertEquals(1, notices)
    }

    @Test
    fun `a Lock arriving between the comparison and the lift waits and stays`() {
        LockDecisionStore.clear(context)
        LockState.set(context, LockActivity.MODE_LOCKED, issuedAtMs = 1_000)
        val inLift = CountDownLatch(1)
        val proceed = CountDownLatch(1)
        var liftedAction: LockDecisionAction? = null
        val answer = header("unlocked", 5_000)
        val applier = Thread {
            liftedAction = LockDecisionApplier.onPollAnswer(
                context, "dev-1", answer,
                liftManualLock = {
                    inLift.countDown()
                    proceed.await(5, TimeUnit.SECONDS)
                    LockState.clear(context)
                },
                onLifted = { },
            )
        }
        applier.start()
        assertTrue("the lift is in progress", inLift.await(5, TimeUnit.SECONDS))
        // A new Lock arrives by push right now, while the decision's read-compare-lift step owns the write lock.
        val newLock = Thread { LockState.set(context, LockActivity.MODE_LOCKED, nowMs = 77, issuedAtMs = 6_000) }
        newLock.start()
        Thread.sleep(150)
        assertTrue("the new Lock waits for the decision's step", newLock.isAlive)
        proceed.countDown()
        applier.join(5_000)
        newLock.join(5_000)
        assertEquals(LockDecisionAction.LIFT_MANUAL_LOCK, liftedAction)
        assertEquals("the Lock that arrived in between stays", LockActivity.MODE_LOCKED, LockState.mode(context))
        assertEquals(6_000L, LockState.issuedAtMs(context) ?: -1L)
        assertEquals(5_000L, LockDecisionStore.load(context, "dev-1").revision)
    }

    @Test
    fun `a delayed answer for the old pairing neither applies nor clears the new pairing's store`() {
        LockDecisionStore.clear(context)
        // The new pairing already recorded a decision.
        LockDecisionStore.record(context, "device-B", ParentLockDecision.STATE_LOCKED, 9_000)
        // Reading for the old pairing starts from nothing and leaves the new pairing's store alone.
        val old = LockDecisionStore.load(context, "device-A")
        assertEquals(0L, old.revision)
        assertNull(old.state)
        assertEquals(9_000L, LockDecisionStore.load(context, "device-B").revision)
        // A delayed answer for the old pairing arrives: the live pairing is now B.
        LockState.set(context, LockActivity.MODE_LOCKED, issuedAtMs = 1_000)
        var lifts = 0
        assertEquals(
            LockDecisionAction.IGNORE,
            LockDecisionApplier.onPollAnswer(
                context, "device-A", header("unlocked", 9_500),
                isLivePairing = { false },
                liftManualLock = { lifts++; LockState.clear(context) },
                onLifted = { lifts++ },
            ),
        )
        assertEquals(0, lifts)
        assertEquals(LockActivity.MODE_LOCKED, LockState.mode(context))
        assertEquals("device-B keeps its revision", 9_000L, LockDecisionStore.load(context, "device-B").revision)
        assertEquals("and no store was written for device-A", 0L, LockDecisionStore.load(context, "device-A").revision)
        // The live pairing's own answer applies.
        assertEquals(
            LockDecisionAction.LIFT_MANUAL_LOCK,
            LockDecisionApplier.onPollAnswer(
                context, "device-B", header("unlocked", 9_500),
                isLivePairing = { true },
                liftManualLock = { LockState.clear(context) },
                onLifted = { },
            ),
        )
        assertEquals(9_500L, LockDecisionStore.load(context, "device-B").revision)
    }

    @Test
    fun `after the end of protection an old locked answer never locks again`() {
        LockDecisionStore.clear(context)
        // The end of protection clears the manual Lock (LockState none) and the store may hold nothing or an old row.
        LockState.set(context, LockState.MODE_NONE)
        assertEquals(
            LockDecisionAction.RECORD_ONLY,
            LockDecisionApplier.onPollAnswer(context, "dev-1", header("locked", 4_000), liftManualLock = { throw AssertionError("no lift for locked") }, onLifted = { }),
        )
        assertEquals("an old locked answer never locks on its own", LockState.MODE_NONE, LockState.mode(context))
        // An older unlocked after it changes nothing; a newer unlocked has nothing to lift and only records.
        assertEquals(LockDecisionAction.IGNORE, LockDecisionApplier.onPollAnswer(context, "dev-1", header("unlocked", 3_000), liftManualLock = { }, onLifted = { }))
        assertEquals(LockDecisionAction.RECORD_ONLY, LockDecisionApplier.onPollAnswer(context, "dev-1", header("unlocked", 5_000), liftManualLock = { throw AssertionError("nothing to lift") }, onLifted = { }))
        assertEquals(LockState.MODE_NONE, LockState.mode(context))
        assertEquals(5_000L, LockDecisionStore.load(context, "dev-1").revision)
    }

    @Test
    fun `a new pairing starts with no decision and never clears the old pairing's store`() {
        LockDecisionStore.clear(context)
        LockDecisionApplier.onPollAnswer(context, "old-device", header("locked", 9_000), liftManualLock = { }, onLifted = { })
        assertEquals(9_000L, LockDecisionStore.load(context, "old-device").revision)
        // The phone is paired again: the new device id holds nothing.
        val fresh = LockDecisionStore.load(context, "new-device")
        assertEquals(0L, fresh.revision)
        assertNull(fresh.state)
        // The old pairing's store is untouched by that read (a delayed answer for it must not wipe the new one either).
        assertEquals(9_000L, LockDecisionStore.load(context, "old-device").revision)
        // An answer for the old device while the live pairing is the new one is ignored.
        var lifted = false
        assertEquals(
            LockDecisionAction.IGNORE,
            LockDecisionApplier.onPollAnswer(context, "old-device", header("unlocked", 9_500), isLivePairing = { false }, liftManualLock = { lifted = true }, onLifted = { }),
        )
        assertFalse(lifted)
        // The new pairing records its own decision and the store now belongs to it.
        LockDecisionStore.record(context, "new-device", ParentLockDecision.STATE_LOCKED, 100)
        assertEquals(100L, LockDecisionStore.load(context, "new-device").revision)
        assertEquals(0L, LockDecisionStore.load(context, "old-device").revision)
    }

    @Test
    fun `missing or malformed answer changes nothing`() {
        LockDecisionStore.clear(context)
        LockState.set(context, LockActivity.MODE_LOCKED, issuedAtMs = 1_000)
        var lifted = false
        for (bad in listOf(null, "", "garbage", """{"state":"unlocked"}""", """{"state":"locked","revision":0,"decidedAt":"1970-01-01T00:00:00.000Z"}""")) {
            assertEquals(LockDecisionAction.IGNORE, LockDecisionApplier.onPollAnswer(context, "dev-1", bad, liftManualLock = { lifted = true }, onLifted = { }))
        }
        // Also malformed: a number far ahead of the answer's own server time.
        assertEquals(
            LockDecisionAction.IGNORE,
            LockDecisionApplier.onPollAnswer(
                context, "dev-1", header("unlocked", 10_000_000),
                serverTimeMs = 1_000,
                liftManualLock = { lifted = true },
                onLifted = { },
            ),
        )
        assertFalse(lifted)
        assertEquals(LockActivity.MODE_LOCKED, LockState.mode(context))
        assertEquals(0L, LockDecisionStore.load(context, "dev-1").revision)
    }

    @Test
    fun `lifted after 25 hours offline through the applier, and a newer Lock afterwards stays locked`() {
        LockDecisionStore.clear(context)
        val lockAt = 100_000L
        LockState.set(context, LockActivity.MODE_LOCKED, issuedAtMs = lockAt)
        val unlockedRevision = lockAt + 25L * 60 * 60 * 1000
        var lifts = 0
        val action = LockDecisionApplier.onPollAnswer(
            context, "dev-1",
            header("unlocked", unlockedRevision),
            serverTimeMs = unlockedRevision + 1_000,
            liftManualLock = { lifts++; LockState.clear(context) },
            onLifted = { },
        )
        assertEquals(LockDecisionAction.LIFT_MANUAL_LOCK, action)
        assertEquals(1, lifts)
        assertEquals(LockState.MODE_NONE, LockState.mode(context))
        assertEquals(unlockedRevision, LockDecisionStore.load(context, "dev-1").revision)

        // Locked again after that: the newer locked answer only records (the command raises it); an older unlock
        // than that locked revision changes nothing.
        assertEquals(LockDecisionAction.RECORD_ONLY, LockDecisionApplier.onPollAnswer(context, "dev-1", header("locked", unlockedRevision + 5), liftManualLock = { lifts++ }, onLifted = { }))
        assertEquals(LockDecisionAction.IGNORE, LockDecisionApplier.onPollAnswer(context, "dev-1", header("unlocked", unlockedRevision + 2), liftManualLock = { lifts++ }, onLifted = { }))
        assertEquals(1, lifts)
        assertEquals(ParentLockDecision.STATE_LOCKED, LockDecisionStore.load(context, "dev-1").state)
    }

    @Test
    fun `reconnect during bedtime - the manual Lock lifts, bedtime is never lifted or suppressed`() {
        LockDecisionStore.clear(context)
        val lockAt = 50_000L
        LockState.set(context, LockActivity.MODE_LOCKED, issuedAtMs = lockAt)
        var lifts = 0
        assertEquals(
            LockDecisionAction.LIFT_MANUAL_LOCK,
            LockDecisionApplier.onPollAnswer(context, "dev-1", header("unlocked", lockAt + 10_000), liftManualLock = { lifts++; LockState.clear(context) }, onLifted = { }),
        )
        assertEquals(1, lifts)
        assertEquals(LockState.MODE_NONE, LockState.mode(context))
        // Bedtime is rules, not the parent's Lock: `locked` decisions never raise it and an `unlocked` one never
        // suppresses it (unlike a fresh `unlock` command, which has its own bedtime rule in CommandDispatcher).
        LockState.set(context, LockActivity.MODE_BEDTIME)
        assertEquals(LockDecisionAction.RECORD_ONLY, LockDecisionApplier.onPollAnswer(context, "dev-1", header("unlocked", lockAt + 20_000), liftManualLock = { lifts++ }, onLifted = { }))
        assertEquals("bedtime stays", LockActivity.MODE_BEDTIME, LockState.mode(context))
        assertEquals(1, lifts)
    }

    private fun pollerWith(
        api: ApiService, settings: AgentSettings, dispatcher: CommandDispatcher,
    ): CommandPoller = CommandPoller(
        context = context,
        api = api,
        settings = settings,
        dispatcher = dispatcher,
        unlinkPolicy = Mockito.mock(UnlinkPolicy::class.java),
        unlinker = Mockito.mock(DeviceUnlinker::class.java),
        consent = Mockito.mock(ConsentState::class.java),
        rules = Mockito.mock(RuleRepository::class.java),
    )

    private suspend fun stubSettings(settings: AgentSettings, deviceId: String) {
        Mockito.`when`(settings.isSignAndUploadAllowed()).thenReturn(true)
        Mockito.`when`(settings.deviceId()).thenReturn(deviceId)
        Mockito.`when`(settings.pushToken()).thenReturn("tok")
        Mockito.`when`(settings.uploadedPushToken()).thenReturn("tok")
    }

    private fun answerHeaders(decision: String, dateUtc: String): Headers = Headers.Builder()
        .add(LockDecisionApplier.HEADER, decision)
        .add("Date", dateUtc)
        .add("X-Push-Token", "on-file")
        .build()

    private fun stubLiftingDispatcher(dispatcher: CommandDispatcher, lifts: (() -> Unit) -> Unit) {
        Mockito.`when`(dispatcher.liftManualLockForDecision()).thenAnswer {
            lifts.invoke()
            CommandOutcome.Applied()
        }
    }

    @Test
    fun `CommandPoller pollOnce applies a newer unlocked decision on an empty 200 answer after 25 h offline`() = runBlocking {
        LockDecisionStore.clear(context)
        val lockAt = 100_000L
        val answerAt = lockAt + 25L * 60 * 60 * 1000
        LockState.set(context, LockActivity.MODE_LOCKED, nowMs = lockAt, issuedAtMs = lockAt)
        val api = Mockito.mock(ApiService::class.java)
        val settings = Mockito.mock(AgentSettings::class.java)
        val dispatcher = Mockito.mock(CommandDispatcher::class.java)
        stubSettings(settings, "dev-1")
        var lifts = 0
        stubLiftingDispatcher(dispatcher) { lifts++; LockState.clear(context) }
        val response = responseWith(answerHeaders(header("unlocked", answerAt), "Thu, 31 Dec 2026 13:00:00 GMT"))
        Mockito.`when`(api.getCommandsWithCadence("dev-1", 1, 1)).thenReturn(response)

        pollerWith(api, settings, dispatcher).pollOnce()

        assertEquals("the manual Lock was lifted", LockState.MODE_NONE, LockState.mode(context))
        assertEquals(1, lifts)
        assertEquals(answerAt, LockDecisionStore.load(context, "dev-1").revision)
    }

    @Test
    fun `LocationService pollCommandsOnce applies a newer unlocked decision on an empty 200 answer after 25 h offline`() = runBlocking {
        LockDecisionStore.clear(context)
        val lockAt = 200_000L
        val answerAt = lockAt + 25L * 60 * 60 * 1000
        LockState.set(context, LockActivity.MODE_LOCKED, nowMs = lockAt, issuedAtMs = lockAt)
        val api = Mockito.mock(ApiService::class.java)
        val settings = Mockito.mock(AgentSettings::class.java)
        val dispatcher = Mockito.mock(CommandDispatcher::class.java)
        val positions = Mockito.mock(PositionUploads::class.java)
        stubSettings(settings, "dev-1")
        var lifts = 0
        stubLiftingDispatcher(dispatcher) { lifts++; LockState.clear(context) }
        Mockito.`when`(positions.stayAwake()).thenReturn({ })
        val response = responseWith(answerHeaders(header("unlocked", answerAt), "Thu, 31 Dec 2026 13:00:00 GMT"))
        Mockito.`when`(api.getCommandsWithCadence("dev-1", 1, 1)).thenReturn(response)

        val service = Robolectric.buildService(LocationService::class.java).get()
        service.api = api
        service.settings = settings
        service.dispatcher = dispatcher
        service.consentState = Mockito.mock(ConsentState::class.java)
        service.commandPoller = pollerWith(api, settings, dispatcher)
        service.usage = Mockito.mock(com.familyshield.agent.telemetry.UsageReporter::class.java)
        service.positions = positions

        service.pollCommandsOnce()

        assertEquals("the manual Lock was lifted", LockState.MODE_NONE, LockState.mode(context))
        assertEquals(1, lifts)
        assertEquals(answerAt, LockDecisionStore.load(context, "dev-1").revision)
    }

    @Test
    fun `a 428 answer still throws and applies no decision`() = runBlocking {
        LockDecisionStore.clear(context)
        val lockAt = 300_000L
        LockState.set(context, LockActivity.MODE_LOCKED, nowMs = lockAt, issuedAtMs = lockAt)
        val api = Mockito.mock(ApiService::class.java)
        val settings = Mockito.mock(AgentSettings::class.java)
        val dispatcher = Mockito.mock(CommandDispatcher::class.java)
        stubSettings(settings, "dev-1")
        var lifts = 0
        stubLiftingDispatcher(dispatcher) { lifts++; LockState.clear(context) }
        val headers = answerHeaders(header("unlocked", lockAt + 60_000), "Thu, 31 Dec 2026 13:00:00 GMT")
        val refused: Response<List<DeviceCommandDto>> = Response.error(428, """{"error":"parental_consent_required"}""".toResponseBody(), headers)
        Mockito.`when`(api.getCommandsWithCadence("dev-1", 1, 1)).thenReturn(refused)

        val failed = runCatching { pollerWith(api, settings, dispatcher).pollOnce() }.isFailure

        assertTrue("the 428 is still thrown to the caller", failed)
        assertEquals("no lift on a refusal", 0, lifts)
        assertEquals(LockActivity.MODE_LOCKED, LockState.mode(context))
        assertEquals(0L, LockDecisionStore.load(context, "dev-1").revision)
    }

    @Test
    fun `the wiring rows`() {
        val root = listOf(File("src/main/java"), File("app/src/main/java")).first(File::exists)
        val applier = root.resolve("com/familyshield/agent/enforcement/LockDecision.kt").readText()
        assertTrue("the applier lifts through the dispatcher's clear", applier.contains("liftManualLock()"))
        assertTrue("then takes the shown page down and raises what still holds without it",
            applier.contains("LockRebindProcessSettle.onManualLockLifted(context)"))
        assertTrue("read, compare and lift are one step under the Lock's write lock",
            applier.contains("LockState.withWriteLock {"))
        assertTrue("lift first, then store: a failed lift records nothing",
            applier.contains("if (!cleared)") && applier.contains("LockDecisionStore.record(context, deviceId, decision.state, decision.revision)"))
        assertTrue("the pairing that asked is compared again when the answer is applied",
            applier.contains("if (!isLivePairing()) return LockDecisionAction.IGNORE"))
        assertTrue("a revision far ahead of the answer's server time is malformed",
            applier.contains("MAX_FUTURE_SKEW_MS") && applier.contains("revision > serverTimeMs + MAX_FUTURE_SKEW_MS"))
        assertTrue("there is no local-end watermark on Android (Ahmed 8249863118)",
            !applier.contains("rememberLocalEnd") && !applier.contains("local_end_ms") && !applier.contains("watermark"))
        assertTrue("loading another pairing's store never clears it (Codex 8249694355)",
            !applier.contains("prefs.edit().clear()"))
        val store = applier.substringAfter("object LockDecisionStore").substringBefore("object LockDecisionApplier")
        assertTrue("the store never clears on load", !store.substringAfter("fun load(").substringBefore("fun record(").contains(".clear()"))
        val lockState = root.resolve("com/familyshield/agent/enforcement/LockState.kt").readText()
        assertTrue("every write of the stored Lock takes the same lock", lockState.contains("private val WRITE_LOCK = Any()") && lockState.contains("fun <T> withWriteLock(block: () -> T): T = synchronized(WRITE_LOCK) { block() }"))
        assertTrue("LockState.set takes it", lockState.substringAfter("fun set(").substringBefore("fun clear(").contains("synchronized(WRITE_LOCK)"))
        assertTrue("LockState.clear takes it", lockState.substringAfter("fun clear(").substringBefore("fun sinceMs(").contains("synchronized(WRITE_LOCK)"))
        val poller = root.resolve("com/familyshield/agent/commands/CommandPoller.kt").readText()
        val shared = poller.substringAfter("internal suspend fun runPollAfterResponse(").substringBefore("\n}")
        assertTrue("the shared step applies the decision after the commands and before hydration",
            shared.indexOf("dispatchCommands()") in 0 until shared.indexOf("applyLockDecision()") &&
                shared.indexOf("applyLockDecision()") in 0 until shared.indexOf("hydrateMissingToken()"))
        val pollOnce = poller.substringAfter("suspend fun pollOnce()").substringBefore("fun applyLockDecisionAnswer(")
        assertTrue("CommandPoller.pollOnce passes the decision step after its commands",
            pollOnce.contains("applyLockDecision = {") && pollOnce.contains("applyLockDecisionAnswer(deviceId"))
        assertTrue("one place applies the answer and checks the live pairing",
            poller.contains("val stillLive = settings.deviceId() == deviceId") && poller.contains("isLivePairing = { stillLive }") && poller.contains("serverTimeMs = serverClock?.now()?.toEpochMilli()"))
        val service = root.resolve("com/familyshield/agent/services/LocationService.kt").readText()
        val servicePoll = service.substringAfter("internal suspend fun pollCommandsOnce()").substringBefore("private suspend fun tamperChecksOnce")
        assertTrue("LocationService pollCommandsOnce passes the decision step through the same call",
            servicePoll.contains("applyLockDecision = {") && servicePoll.contains("commandPoller.applyLockDecisionAnswer("))
        assertTrue("after its commands and before hydration",
            servicePoll.indexOf("uploadWhileAwake()") in 0 until servicePoll.indexOf("applyLockDecision = {") &&
                servicePoll.indexOf("applyLockDecision = {") in 0 until servicePoll.indexOf("hydrateMissingToken = {"))
        val dispatcher = root.resolve("com/familyshield/agent/commands/CommandDispatcher.kt").readText()
        assertTrue("the manual lift clears only the manual overlay (no bedtime suppression)",
            dispatcher.contains("internal fun liftManualLockForDecision(): CommandOutcome = clearManualOverlay()"))
        val unlinker = root.resolve("com/familyshield/agent/network/DeviceUnlinker.kt").readText()
        assertTrue("an unlinked phone clears the decision store", unlinker.contains("LockDecisionStore.clear(context)"))
        assertTrue("the store is keyed by device id (a new pairing starts clean)", applier.contains("if (prefs.getString(KEY_DEVICE, null) != deviceId) return Stored(null, 0L)"))
    }
}
