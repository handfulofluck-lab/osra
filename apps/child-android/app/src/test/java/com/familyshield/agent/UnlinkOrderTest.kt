package com.familyshield.agent

import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.network.DeviceRevoked
import com.familyshield.agent.network.UnlinkPolicy
import com.familyshield.agent.network.UnlinkStep
import com.familyshield.agent.network.buildUnlinkSteps
import com.familyshield.agent.network.runUnlinkSteps
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Issue #465 review: three rows for the three findings that changed the code.
 *
 * The first two are the **order** finding. `RuleRepository.decide` fails closed when the phone is paired
 * and no rules are cached (AND-03), which is the right default for a phone whose rules have not arrived
 * yet — and the worst possible state to strand a deleted family's phone in. Forgetting the rules before
 * clearing the pairing left exactly that window, and a throw from `clearPairing()` would have made it
 * permanent: every app blocked, no parent to fix it.
 */
class UnlinkOrderTest {

    private fun decide(packageId: String, rules: com.familyshield.agent.network.dto.RuleSetDto?, paired: Boolean) =
        RuleRepository.decide(
            packageId = packageId,
            ruleSet = rules,
            paired = paired,
            consentPaused = false,
            essential = { false },
            rulesDecision = { RuleRepository.Decision.BLOCK },
        )

    @Test
    fun `after the unlink an ordinary app is allowed, which is why the pairing goes first`() {
        // The state `DeviceUnlinker` now reaches: pairing cleared, rules gone. Nothing enforces.
        assertEquals(RuleRepository.Decision.ALLOW, decide("com.example.game", null, paired = false))
    }

    @Test
    fun `paired with no rules would block every app, which is the state the order avoids`() {
        // The state the old order could strand: still paired, rules already forgotten.
        // Mutant: swap `clearPairing()` and `forgetRules()` back and a throw from the first leaves the
        // phone here permanently — every non-essential app blocked, with no parent to reverse it.
        assertEquals(RuleRepository.Decision.BLOCK, decide("com.example.game", null, paired = true))
    }

    @Test
    fun `the shared answer path stops the poll only for a confirmed revocation`() {
        // The composition `CommandPoller.onPollAnswer` performs, in the order it performs it. The wiring
        // itself (a Service and a Worker) is not JVM-reachable; this pins the decision, and Claude's
        // `LocationService skips the shared call` fault is what proves the wiring.
        val policy = UnlinkPolicy()
        assertEquals("a plain 401 is not a revocation", false, DeviceRevoked.isRevoked(401, null))
        assertTrue(DeviceRevoked.isRevoked(401, DeviceRevoked.codeFromBody("""{"error":"device_revoked"}""")))
        assertFalse("one answer does not stop the poll", policy.onDeviceRevoked(0L))
        assertTrue("the second, a minute later, does", policy.onDeviceRevoked(60_000L))
        assertFalse(policy.shouldPoll())
    }

    // ---- U5–U7: the sequence itself, which the first version of these rows never reached ----------

    /** The **production** list (`buildUnlinkSteps`), with each step recording its own name. */
    private fun steps(record: MutableList<String>, throwing: Set<String> = emptySet()): List<UnlinkStep> {
        fun step(name: String): suspend () -> Unit = {
            record += name
            if (name in throwing) throw IllegalStateException("$name failed")
        }
        return buildUnlinkSteps(
            stopVpn = step("vpn"),
            clearLock = step("lock"),
            stopLocation = step("location"),
            clearPairing = step("pairing"),
            forgetRules = step("rules"),
            removeAdmin = step("admin"),
            notify = step("notice"),
        )
    }

    @Test
    fun `U5 the recorded order is pending, vpn, lock, location, pairing, rules, admin, notice, then pending cleared`() =
        runBlocking {
            val record = mutableListOf<String>()
            val done = runUnlinkSteps(
                steps = steps(record),
                markPending = { record += "pending=true" },
                clearPending = { record += "pending=false" },
                isAdminActive = { false },
            )
            assertTrue(done)
            assertEquals(
                listOf(
                    "pending=true", "vpn", "lock", "location", "pairing", "rules", "admin", "notice", "pending=false",
                ),
                record,
            )
        }

    /**
     * Issue #472 review: the service that saw the `401` is the one still running, and no unlink step
     * used to stop it — the ongoing location notification survived the unlink until the process died.
     * It is stopped **before** the pairing is cleared, so no poll can run in the window where the
     * device id is gone but the service is still alive.
     *
     * Mutants: drop the `location` step from `buildUnlinkSteps` → the first assertion; move it after
     * `admin` → the second.
     */
    @Test
    fun `U8 the production list stops the location service before it clears the pairing (#472 review)`() {
        val names = steps(mutableListOf()).map { it.name }
        assertTrue("the location step must be in the production list, found $names", "location" in names)
        assertTrue(
            "location must precede pairing, found $names",
            names.indexOf("location") < names.indexOf("pairing"),
        )
        // And it must not be last: the notice is what tells the family, and it reads after the rest.
        assertTrue("the notice stays last, found $names", names.last() == "notice")
    }

    /**
     * Issue #472 review: on a paired phone the unlink runs inside `LocationService`'s own scope, and the
     * `location` step stops that service — whose `onDestroy` cancels the scope. Every later suspending
     * step then threw `CancellationException`, which `runCatching` swallowed, so the pairing could stay
     * stored while the admin was removed and the notice already shown.
     *
     * Mutant: drop `withContext(NonCancellable)` from `runUnlinkSteps` and this row fails with an empty
     * `ran` and `cleared == false`.
     */
    @Test
    fun `U9 cancelling the caller mid-sequence does not skip the later steps`() = runBlocking {
        val ran = mutableListOf<String>()
        var cleared = false
        lateinit var caller: Job
        caller = launch {
            runUnlinkSteps(
                steps = listOf(
                    // What stopService does to LocationService's scope.
                    UnlinkStep("location") { caller.cancel() },
                    UnlinkStep("pairing") { yield(); ran += "pairing" },
                    UnlinkStep("admin") { yield(); ran += "admin" },
                ),
                markPending = {},
                clearPending = { yield(); cleared = true },
                isAdminActive = { false },
            )
        }
        caller.join()
        assertEquals(listOf("pairing", "admin"), ran)
        assertTrue("the pending flag is cleared once the sequence finished", cleared)
    }

    @Test
    fun `U6 one failing step does not skip the rest, and the flag stays set`() = runBlocking {
        val record = mutableListOf<String>()
        val done = runUnlinkSteps(
            steps = steps(record, throwing = setOf("pairing")),
            markPending = { record += "pending=true" },
            clearPending = { record += "pending=false" },
            isAdminActive = { false },
        )
        assertFalse("not done, so the next start runs it again", done)
        // Mutant: wrap the whole loop in one runCatching and `rules`, `admin` and `notice` disappear.
        assertTrue(record.containsAll(listOf("rules", "admin", "notice")))
        assertFalse("and the flag is not cleared", record.contains("pending=false"))
    }

    @Test
    fun `U7 an admin grant still active after the steps keeps the flag`() = runBlocking {
        val record = mutableListOf<String>()
        val done = runUnlinkSteps(
            steps = steps(record),
            markPending = { record += "pending=true" },
            clearPending = { record += "pending=false" },
            isAdminActive = { true },
            adminWaitMs = 300L,
        )
        assertFalse("removeAdmin did not take, so this is unfinished work", done)
        assertFalse(record.contains("pending=false"))
    }

    @Test
    fun `U10 Android switches the admin off a moment later, and the removal still finishes`() = runBlocking {
        val record = mutableListOf<String>()
        var answers = 0
        val done = runUnlinkSteps(
            steps = steps(record),
            markPending = { record += "pending=true" },
            clearPending = { record += "pending=false" },
            isAdminActive = { ++answers < 4 },
        )
        assertTrue(done)
        assertEquals("pending=false", record.last())
    }

    @Test
    fun `U11 an unwritten pending mark stops before the first removal step`() = runBlocking {
        val record = mutableListOf<String>()
        val done = runUnlinkSteps(
            steps = steps(record),
            markPending = { throw IllegalStateException("disk full") },
            clearPending = { record += "pending=false" },
            deletePin = { record += "pin"; true },
            isAdminActive = { false },
        )
        assertFalse(done)
        // Mutant: ignore the markPending failure and every removal step runs before success is reported.
        assertEquals(emptyList<String>(), record)
    }
}
