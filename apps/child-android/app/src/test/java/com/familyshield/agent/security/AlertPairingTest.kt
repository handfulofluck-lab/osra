package com.familyshield.agent.security

import com.familyshield.agent.security.AlertPairing.Owed
import com.familyshield.agent.security.AlertPairing.Step
import java.io.File
import java.io.IOException
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** A waiting alert stays with the pairing it belongs to, also when the phone can't read which one that is. */
class AlertPairingTest {
    @get:Rule
    val folder = TemporaryFolder()

    private class Alert(val name: String, val tags: Set<String>, val origin: String?)

    /** The jobs of a phone. */
    private val waiting = ArrayList<Alert>()
    private val pairing by lazy { AlertPairing(folder.root) }
    private val copy get() = File(folder.root, AlertPairing.COPY)

    private fun job(name: String, settingsSay: String?, by: AlertPairing = pairing): Alert {
        val origin = by.originOf(settingsSay)
        return Alert(name, setOfNotNull(WORKER, origin.tag), origin.deviceId)
    }

    private fun queue(name: String, settingsSay: String?, by: AlertPairing = pairing) {
        waiting += job(name, settingsSay, by)
    }

    private fun queueFromAnOlderVersion(name: String, origin: String?) {
        waiting += Alert(name, setOf(WORKER), origin)
    }

    private fun step(alert: Alert, on: AlertPairing = AlertPairing(folder.root)): Step =
        AlertPairing.stepFor(alert.tags, alert.origin, on.now())

    /** What the waiting jobs would do now, on a phone that belongs to [present] and has just started again. */
    private fun sent(present: String): List<String> = waiting
        .filter { step(it) == Step.GO_ON }
        .filter { it.origin == null || it.origin == present }
        .map { it.name }

    private fun discarded() = waiting.filter { step(it) == Step.DISCARD }.map { it.name }

    @Test
    fun `the second copy names the pairing`() = runBlocking<Unit> {
        assertTrue(pairing.settle { "one" })
        queue("alert", settingsSay = null)
        assertEquals("one", waiting.single().origin)
        assertEquals(listOf("alert"), sent("one"))
        assertEquals(emptyList<String>(), sent("two"))
    }

    @Test
    fun `an alert without a name for its pairing`() = runBlocking<Unit> {
        queue("alert", settingsSay = null)
        assertNull(waiting.single().origin)
        assertEquals(listOf("alert"), sent("one"))
        assertTrue(pairing.settle { "one" })
        assertEquals(listOf("alert"), sent("one"))
    }

    @Test
    fun `a new pairing has its own alerts`() = runBlocking<Unit> {
        queueFromAnOlderVersion("old, no id", null)
        queueFromAnOlderVersion("old, with id", "one")
        queue("known", settingsSay = "one")
        queue("unknown", settingsSay = null)
        assertTrue(pairing.settle { "one" })
        assertTrue(pairing.begin())
        assertTrue(pairing.settle { "two" })
        assertEquals(emptyList<String>(), sent("two"))
        assertEquals(listOf("old, no id", "unknown"), discarded())
        assertEquals("two", copy.readLines().first())
        assertEquals(Owed.NO, pairing.owed())
    }

    /** osra-security#186. */
    @Test
    fun `a job that is stored late belongs to its own round`() = runBlocking<Unit> {
        assertTrue(pairing.begin())
        val late = job("first", settingsSay = null)
        assertTrue(pairing.begin())
        val own = job("second", settingsSay = null)
        assertTrue(pairing.settle { "two" })
        val afterStart = AlertPairing(folder.root)
        assertTrue(afterStart.settle { "two" })
        waiting += late
        waiting += own
        repeat(2) {
            assertEquals(listOf("second"), sent("two"))
            assertEquals(listOf("first"), discarded())
            assertTrue(afterStart.settle { "two" })
        }
    }

    @Test
    fun `until it is settled an unknown one waits`() = runBlocking<Unit> {
        assertTrue(pairing.settle { "one" })
        copy.delete()
        queue("unknown before", settingsSay = null)
        queue("known before", settingsSay = "one")
        assertTrue(pairing.begin())
        queue("known after", settingsSay = "two")
        queue("unknown after", settingsSay = null)
        assertEquals(listOf("known after"), sent("two"))
        assertEquals(emptyList<String>(), discarded())
        assertTrue(pairing.settle { "two" })
        assertEquals(listOf("known after", "unknown after"), sent("two"))
        assertEquals(listOf("unknown before"), discarded())
    }

    @Test
    fun `three pairings, each with its own alerts`() = runBlocking<Unit> {
        assertTrue(pairing.begin())
        queue("unknown in two", settingsSay = null)
        assertTrue(pairing.settle { "two" })
        assertEquals(listOf("unknown in two"), sent("two"))
        assertTrue(pairing.begin())
        queue("unknown in three", settingsSay = null)
        assertTrue(pairing.settle { "three" })
        assertEquals(listOf("unknown in three"), sent("three"))
    }

    @Test
    fun `the mark comes before the second copy`() = runBlocking<Unit> {
        assertTrue(pairing.settle { "one" })
        assertTrue(pairing.begin())
        assertEquals("one", copy.readLines().first())
        assertNull(pairing.originOf(null).deviceId)
    }

    @Test
    fun `the mark stays until the second copy is written`() = runBlocking<Unit> {
        assertTrue(pairing.settle { "one" })
        assertTrue(pairing.begin())
        copy.delete()
        File(copy, "in the way").mkdirs()
        assertFalse(pairing.settle { "two" })
        assertEquals(Owed.YES, pairing.owed())
        copy.deleteRecursively()
        assertTrue(pairing.settle { "two" })
        assertEquals("two", copy.readLines().first())
    }

    @Test
    fun `a second copy that can't be read says nothing`() {
        queue("alert", settingsSay = null)
        File(copy, "in the way").mkdirs()
        assertEquals(Step.WAIT, step(waiting.single()))
    }

    @Test
    fun `without a folder`() = runBlocking<Unit> {
        queue("alert", settingsSay = null, by = AlertPairing(File(folder.root, "not there")))
        assertEquals(Step.WAIT, step(waiting.single()))
        assertTrue(pairing.begin())
        assertTrue(pairing.settle { "two" })
        assertEquals(Step.WAIT, step(waiting.single()))
        assertEquals(Step.WAIT, step(Alert("old, no id", setOf(WORKER), null), on = AlertPairing(File(folder.root, "not there"))))
    }

    @Test
    fun `the same pairing keeps its alerts`() = runBlocking<Unit> {
        assertTrue(pairing.settle { "one" })
        queue("known", settingsSay = "one")
        queueFromAnOlderVersion("old, no id", null)
        repeat(3) { assertTrue(pairing.settle { "one" }) }
        assertEquals(listOf("known", "old, no id"), sent("one"))
    }

    @Test
    fun `without the settings the mark stays`() = runBlocking<Unit> {
        queue("known", settingsSay = "one")
        assertTrue(pairing.begin())
        assertFalse(pairing.settle { throw IOException("unreadable") })
        assertEquals(Owed.YES, pairing.owed())
    }

    @Test
    fun `no mark, no request`() = runBlocking<Unit> {
        var asked = 0
        val none = AlertPairing(File(folder.root, "not there"))
        val error = runCatching { none.during({ null }) { asked++; true } }.exceptionOrNull()
        assertTrue(error is AlertPairing.CannotNote)
        assertEquals(0, asked)
    }

    @Test
    fun `a refused request changes nothing`() = runBlocking<Unit> {
        assertTrue(pairing.settle { "one" })
        queueFromAnOlderVersion("old, no id", null)
        for (name in listOf("in the first", "in the second")) {
            val error = runCatching {
                pairing.during({ "one" }) {
                    queue(name, settingsSay = null)
                    assertTrue(pairing.begin())
                    queue("$name, later", settingsSay = null)
                    throw IOException("refused")
                }
            }.exceptionOrNull()
            assertEquals("refused", error?.message)
            assertEquals(Owed.NO, pairing.owed())
        }
        assertEquals("one", pairing.originOf(null).deviceId)
        assertEquals(waiting.map { it.name }, sent("one"))
        assertEquals(5, waiting.size)
    }

    @Test
    fun `the next start reads what is stored`() = runBlocking<Unit> {
        for (stored in listOf("one", null)) {
            assertTrue(pairing.settle { "one" })
            assertTrue(pairing.begin())
            assertTrue(AlertPairing(folder.root).settle { stored })
            assertEquals(Owed.NO, pairing.owed())
            assertEquals("one", copy.readLines().first())
        }
    }

    @Test
    fun `a request under way keeps the mark`() = runBlocking<Unit> {
        assertTrue(pairing.settle { "one" })
        var stored = "one"
        val saved = pairing.during({ stored }) {
            assertFalse(pairing.settle { stored })
            assertFalse(pairing.settle { null })
            assertEquals(Owed.YES, pairing.owed())
            queue("unknown", settingsSay = null)
            stored = "two"
            true
        }
        assertTrue(saved)
        assertEquals(Owed.NO, pairing.owed())
        assertEquals("two", copy.readLines().first())
        assertEquals(listOf("unknown"), sent("two"))
    }

    @Test
    fun `saving writes the mark anew`() = runBlocking<Unit> {
        val saved = pairing.during({ "two" }) {
            queue("first", settingsSay = null)
            assertTrue(pairing.begin())
            queue("second", settingsSay = null)
            true
        }
        assertTrue(saved)
        assertEquals(listOf("second"), sent("two"))
        assertEquals(listOf("first"), discarded())
    }

    @Test
    fun `nothing saved, nothing marked`() = runBlocking<Unit> {
        val saved = pairing.during({ null }) {
            queue("alert", settingsSay = null)
            false
        }
        assertFalse(saved)
        assertEquals(Owed.NO, pairing.owed())
        assertEquals(listOf("alert"), discarded())
    }

    @Test
    fun `two pairings at the same time`() = runBlocking<Unit> {
        assertTrue(pairing.begin())
        assertFalse(
            pairing.settle {
                assertTrue(pairing.begin())
                "two"
            },
        )
        assertEquals(Owed.YES, pairing.owed())
        assertTrue(pairing.settle { "three" })
        // A look that began before all this and still holds the first id.
        assertTrue(
            pairing.settle {
                assertTrue(pairing.begin())
                assertTrue(pairing.settle { "four" })
                "three"
            },
        )
        assertEquals("four", copy.readLines().first())
    }

    @Test
    fun `without a folder there is no mark`() {
        assertFalse(AlertPairing(File(folder.root, "not there")).begin())
    }

    @Test
    fun `the job that goes on for another keeps its tag`() {
        val tag = requireNotNull(pairing.originOf(null).tag)
        assertEquals(tag, AlertPairing.tagOf(setOf(WORKER, tag)))
        assertNull(AlertPairing.tagOf(setOf(WORKER)))
    }

    /** What the rows above rest on: the places that use it, and that only this worker's jobs are listed. */
    @Test
    fun `it is connected where a pairing and an alert begin`() {
        val root = listOf(File("src/main/java"), File("app/src/main/java")).first(File::exists).resolve("com/familyshield/agent")
        val settings = root.resolve("data/AgentSettings.kt").readText()
        val save = settings.substringAfter("suspend fun savePairing(").substringBefore("suspend fun confirmProtectionRemovedPreSend")
        val noted = save.indexOf("if (testAfterSaveHook == null && !com.familyshield.agent.security.AlertPairing.of(context).begin()) {")
        assertTrue(noted in 1 until save.indexOf("secureWriter.writePairing("))
        val page = root.resolve("setup/PairingActivity.kt").readText().substringAfter("private fun executePair(")
        assertTrue(page.indexOf(".during(") in 1 until page.indexOf("claim(serverUrl, code, name)"))
        val worker = root.resolve("security/TamperAlertWorker.kt").readText()
        assertTrue(worker.contains("AlertPairing.tagOf(tags)?.let(::addTag)"))
        assertTrue(worker.contains("origin.tag?.let(::addTag)"))
        val step = worker.indexOf("AlertPairing.stepFor(")
        assertTrue(step in 1 until worker.indexOf("when (evaluateAlertGate("))
        assertTrue("the ids are read first", worker.indexOf("val deviceId = settings.deviceId()") in 1 until step)
        assertTrue(root.resolve("FamilyShieldApp.kt").readText().split("settleWaitingAlerts()").size == 5)
    }

    private companion object {
        const val WORKER = "com.familyshield.agent.security.TamperAlertWorker"
    }
}
