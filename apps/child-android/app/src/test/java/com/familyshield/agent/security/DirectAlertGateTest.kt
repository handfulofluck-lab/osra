package com.familyshield.agent.security

import com.familyshield.agent.setup.PairingClassifier
import com.familyshield.agent.setup.PairingDecision
import com.familyshield.agent.setup.PairingSeal
import com.familyshield.agent.setup.PairingSnapshot
import java.io.File
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** An alert that is sent straight away stays with the pairing it was raised in, as a queued one does. */
class DirectAlertGateTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val pairing by lazy { AlertPairing(folder.root) }

    private var stored: String? = null
    private var signs = true
    private val posts = ArrayList<String>()
    private val marks = ArrayList<String>()
    private val dispatcher = TamperAlertDispatcher(wasPosted = { it in marks }, recordPosted = { marks += it })

    private fun decision(): PairingDecision {
        val id = stored.orEmpty()
        val child = "child of $id"
        return PairingClassifier.classify(
            if (stored == null) PairingSnapshot(initialized = true, settingsReadable = true, secureReadable = true)
            else PairingSnapshot(
                initialized = true,
                settingsReadable = true,
                secureReadable = signs,
                deviceId = id,
                childId = child,
                enrollmentKey = "env",
                scanScope = "$child:$id",
                pairingFormat = PairingSeal.FORMAT_V1,
                pairingSeal = PairingSeal.compute("tok", "sec", id, child, "env", "$child:$id"),
                deviceToken = "tok".takeIf { signs },
                hmacSecret = "sec".takeIf { signs },
                inProcessVerifiedScope = "$child:$id",
            ),
        )
    }

    private suspend fun pair(id: String) {
        assertTrue(pairing.begin())
        stored = id
        assertTrue(pairing.settle { stored })
    }

    /** What the direct send does with an alert raised with [origin]. */
    private suspend fun send(origin: AlertPairing.Origin, readDecision: suspend () -> PairingDecision = { decision() }) {
        val target = DirectAlertGate(AlertPairing(folder.root), origin).target(
            decision = readDecision,
            childId = { stored?.let { "child of $it" } },
            deviceId = { stored },
        ) ?: return
        dispatcher.dispatch("${target.deviceId}|alert") { posts += target.childId }
    }

    /** The alert is raised now, and its send starts only after [between]. */
    private suspend fun delayed(settingsSay: String?, between: suspend () -> Unit) = coroutineScope {
        val origin = pairing.originOf(settingsSay)
        val start = CompletableDeferred<Unit>()
        val sending = async { start.await(); send(origin) }
        yield()
        between()
        start.complete(Unit)
        sending.await()
    }

    private fun nothingWent() {
        assertEquals("posts", emptyList<String>(), posts)
        assertEquals("marks", emptyList<String>(), marks)
    }

    @Test
    fun `a delayed send across a new pairing posts and marks nothing`() = runBlocking {
        pair("one")
        delayed(settingsSay = "one") { pair("two") }
        nothingWent()
    }

    @Test
    fun `a delayed send in the same pairing posts and marks exactly once`() = runBlocking {
        pair("one")
        delayed(settingsSay = "one") {}
        delayed(settingsSay = "one") {}
        assertEquals(listOf("child of one"), posts)
        assertEquals(listOf("one|alert"), marks)
    }

    @Test
    fun `an alert that could not name its pairing is held to the same rule`() = runBlocking {
        val before = pairing.originOf(null)
        pair("one")
        send(before)
        nothingWent()

        assertTrue(pairing.begin())
        val during = pairing.originOf(null)
        stored = "two"
        assertTrue(pairing.settle { stored })
        send(during)
        assertEquals("raised in the round of this pairing", listOf("child of two"), posts)

        pair("three")
        send(during)
        assertEquals(1, posts.size)
        assertEquals(1, marks.size)
    }

    @Test
    fun `an unclear origin is left to the queued job`() = runBlocking {
        pair("one")
        send(AlertPairing(File(folder.root, "not there")).originOf(null))
        nothingWent()
    }

    @Test
    fun `a removed or unreadable pairing sends nothing`() = runBlocking {
        pair("one")
        delayed(settingsSay = "one") { stored = null }
        nothingWent()
        stored = "one"
        signs = false
        delayed(settingsSay = "one") {}
        nothingWent()
    }

    @Test
    fun `a pairing that changes while the state is read sends nothing`() = runBlocking {
        pair("one")
        send(pairing.originOf("one")) { decision().also { pair("two") } }
        nothingWent()
    }

    /** What the rows above rest on: every caller of the direct send goes through the gate, with one origin for both ways. */
    @Test
    fun `the direct send reads its origin once and asks the gate before anything else`() {
        val worker = source("security/TamperAlertWorker.kt")
        val direct = worker.substringAfter("fun enqueueAndPostImmediately(").substringBefore("internal fun emitAccessibilityRestoredNow(")
        assertEquals(1, direct.split("originNow(").size - 1)
        val order = listOf(
            "val origin = originNow(appContext)",
            "origin = origin,",
            "directAlertScope.launch",
            "directTarget(appContext, origin, settings) ?: return@withTimeout",
            "seedUpgradeLatchIfNeeded(",
            "settings.recordTamperAlert(",
            "postInternalAlert(",
            "settings.markBatteryAlertDelivered(",
        ).map(direct::indexOf)
        assertFalse("each step is there: $order", order.any { it < 0 })
        assertEquals("and in this order", order.sorted(), order)
    }

    /** The other ways of sending at once: the same gate, before anything is written or sent. */
    @Test
    fun `every direct send asks the gate first`() {
        val worker = source("security/TamperAlertWorker.kt")
        assertEquals("one place builds the gate", 1, worker.split("DirectAlertGate(").size - 1)
        assertEquals("the four direct sends and the queued one", 5, worker.split("postInternalAlert(").size - 1)
        val ways = mapOf(
            "suspend fun sendAdminRemoved(" to "directTarget(appContext, event.origin, settings) ?: return false",
            "fun enqueueAndPostGuardTriggeredImmediately(" to "directTarget(appContext, origin, settings) ?: return@withTimeout",
            "fun enqueueAndPostLocationEventImmediately(" to "directTarget(appContext, origin, settings) ?: return@withTimeout",
        )
        for ((way, gate) in ways) {
            val body = worker.substringAfter(way).substringBefore("\n        }\n")
            val order = listOf(gate, "seedUpgradeLatchIfNeeded(", "AlertDto(\n").map(body::indexOf)
            assertFalse("$way $order", order.any { it < 0 })
            assertEquals(way, order.sorted(), order)
            if ("directAlertScope.launch" in body) {
                val raised = body.indexOf("val origin = originNow(appContext)")
                assertTrue(way, raised in 0 until body.indexOf("origin = origin,"))
                assertEquals("read once", 1, body.split("originNow(").size - 1)
            }
        }
    }

    /** The time and the pairing of a removed admin are read in one place and handed on together. */
    @Test
    fun `a removed admin reaches both ways as one event`() {
        val receiver = source("security/GuardianAdminReceiver.kt").substringAfter("AdminDisabledOutcome.TAMPER_ALERT ->")
        val order = listOf(
            "val event = TamperAlertWorker.adminRemovedNow(context)",
            "TamperState.noteAdminRemoved(context, event)",
            "TamperAlertWorker.enqueue(context, event)",
            "TamperAlertWorker.postAdminRemovedNow(context, event)",
        ).map(receiver::indexOf)
        assertFalse("$order", order.any { it < 0 })
        assertEquals(order.sorted(), order)
        val service = source("services/ForegroundCommandHost.kt")
        assertTrue(service.contains("TamperAlertWorker.postAdminRemovedNow(context, event)"))
        assertEquals("both checks read the note once", 2, service.split("TamperState.pendingAdminRemoved(context)").size - 1)
        val worker = source("security/TamperAlertWorker.kt")
        assertTrue(worker.contains("enqueue(origin = event.origin, context = context, type = TYPE_ADMIN_REMOVED, eventAtMs = event.atMs)"))
        assertTrue("the queued job ends only its own event", worker.contains("adminRemoved?.let { TamperState.adminRemovedDone(applicationContext, it) }"))
        val job = worker.substringAfter("private suspend fun doWorkInternal()").substringBefore("SetupCompletionStore")
        assertEquals("a note of another pairing isn't queued again", 2, job.split("forgetAdminDisabledOfAnotherPairing(type)").size - 1)
    }

    private fun source(path: String): String =
        listOf(File("src/main/java"), File("app/src/main/java")).first(File::exists).resolve("com/familyshield/agent/$path").readText()
}
