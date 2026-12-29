package com.familyshield.agent.security

import com.familyshield.agent.security.AlertPairing.Job
import com.familyshield.agent.security.AlertPairing.Owed
import com.familyshield.agent.security.AlertPairing.Step
import java.io.File
import java.io.IOException
import java.util.UUID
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

    /** The job list of a phone. */
    private class Phone : AlertPairing.Jobs {
        val waiting = LinkedHashMap<UUID, Alert>()
        var broken = false
        var whileListing: () -> Unit = {}

        override suspend fun waiting(): List<Job> {
            if (broken) throw IOException("no list")
            return waiting.map { (id, alert) -> Job(id, alert.tags) }.also { whileListing() }
        }

        override suspend fun cancel(ids: List<UUID>) = ids.forEach { waiting.remove(it) }
    }

    private class Alert(val name: String, val tags: Set<String>, val origin: String?)

    private val phone = Phone()
    private val pairing by lazy { AlertPairing(folder.root, phone) }
    private val copy get() = File(folder.root, AlertPairing.COPY)
    private val mark get() = File(folder.root, AlertPairing.MARK)

    private fun queue(name: String, settingsSay: String?, by: AlertPairing = pairing) {
        val origin = by.originOf(settingsSay)
        phone.waiting[UUID.randomUUID()] = Alert(name, setOf(WORKER, origin.tag), origin.deviceId)
    }

    private fun queueFromAnOlderVersion(name: String, origin: String?) {
        phone.waiting[UUID.randomUUID()] = Alert(name, setOf(WORKER), origin)
    }

    /** What the jobs that are left would do now, on a phone that belongs to [present]. */
    private fun sent(present: String): List<String> = phone.waiting.values
        .filter { AlertPairing.stepFor(it.tags, it.origin, pairing.owed()) == Step.GO_ON }
        .filter { it.origin == null || it.origin == present }
        .map { it.name }

    private fun names() = phone.waiting.values.map { it.name }

    @Test
    fun `the second copy names the pairing`() = runBlocking<Unit> {
        assertTrue(pairing.settle { "one" })
        queue("alert", settingsSay = null)
        assertEquals("one", phone.waiting.values.single().origin)
        assertEquals(listOf("alert"), sent("one"))
        assertEquals(emptyList<String>(), sent("two"))
    }

    @Test
    fun `an alert without a name for its pairing`() {
        queue("alert", settingsSay = null)
        assertNull(phone.waiting.values.single().origin)
        assertEquals(listOf("alert"), sent("one"))
    }

    @Test
    fun `a new pairing has its own alerts`() = runBlocking<Unit> {
        queueFromAnOlderVersion("old, no id", null)
        queueFromAnOlderVersion("old, with id", "one")
        queue("known", settingsSay = "one")
        queue("unknown", settingsSay = null)
        assertTrue(pairing.begin())
        assertTrue(pairing.settle { "two" })
        assertEquals(emptyList<String>(), names())
        assertEquals("two", copy.readText())
        assertEquals(Owed.NO, pairing.owed())
    }

    @Test
    fun `the same in two steps`() = runBlocking<Unit> {
        assertTrue(pairing.settle { "one" })
        copy.delete()
        queue("unknown before", settingsSay = null)
        queueFromAnOlderVersion("old, no id", null)
        queue("known before", settingsSay = "one")

        phone.broken = true
        assertTrue(pairing.begin())
        assertFalse(pairing.settle { "two" })
        queue("known after", settingsSay = "two")
        queue("unknown after", settingsSay = null)
        assertEquals(listOf("known after"), sent("two"))

        phone.broken = false
        assertTrue(pairing.settle { "two" })
        assertEquals(listOf("known after", "unknown after"), names())
        assertEquals(listOf("known after", "unknown after"), sent("two"))
    }

    @Test
    fun `three pairings, each with its own alerts`() = runBlocking<Unit> {
        phone.broken = true
        pairing.begin()
        pairing.settle { "two" }
        queue("unknown in two", settingsSay = null)
        pairing.begin()
        phone.broken = false
        assertTrue(pairing.settle { "three" })
        assertEquals(emptyList<String>(), names())
    }

    @Test
    fun `the mark comes before the second copy`() = runBlocking<Unit> {
        assertTrue(pairing.settle { "one" })
        assertTrue(pairing.begin())
        assertEquals("one", copy.readText())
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
        assertEquals("two", copy.readText())
    }

    @Test
    fun `without a folder`() = runBlocking<Unit> {
        queue("alert", settingsSay = null, by = AlertPairing(File(folder.root, "not there"), phone))
        assertEquals(emptyList<String>(), sent("one"))
        assertTrue(pairing.begin())
        assertTrue(pairing.settle { "two" })
        assertEquals(listOf("alert"), names())
        assertEquals(emptyList<String>(), sent("two"))
    }

    @Test
    fun `the same pairing keeps its alerts`() = runBlocking<Unit> {
        assertTrue(pairing.settle { "one" })
        queue("known", settingsSay = "one")
        queueFromAnOlderVersion("old, no id", null)
        repeat(3) { assertTrue(pairing.settle { "one" }) }
        assertEquals(listOf("known", "old, no id"), names())
    }

    @Test
    fun `without the settings the mark stays`() = runBlocking<Unit> {
        queue("known", settingsSay = "one")
        assertTrue(pairing.begin())
        assertFalse(pairing.settle { throw IOException("unreadable") })
        assertEquals(listOf("known"), names())
        assertEquals(Owed.YES, pairing.owed())
    }

    @Test
    fun `no mark, no request`() = runBlocking<Unit> {
        var sent = 0
        val none = AlertPairing(File(folder.root, "not there"), phone)
        val error = runCatching { none.during({ null }) { sent++; true } }.exceptionOrNull()
        assertTrue(error is AlertPairing.CannotNote)
        assertEquals(0, sent)
    }

    @Test
    fun `a refused request changes nothing`() = runBlocking<Unit> {
        assertTrue(pairing.settle { "one" })
        queue("known", settingsSay = "one")
        queueFromAnOlderVersion("old, no id", null)
        for (stored in listOf("one", null)) {
            val error = runCatching {
                pairing.during({ stored }) {
                    assertEquals(Owed.YES, pairing.owed())
                    throw IOException("refused")
                }
            }.exceptionOrNull()
            assertEquals("refused", error?.message)
            assertEquals(Owed.NO, pairing.owed())
        }
        assertEquals("one", pairing.originOf(null).deviceId)
        assertEquals(listOf("known", "old, no id"), names())
    }

    @Test
    fun `the next start reads what is stored`() = runBlocking<Unit> {
        for (stored in listOf("one", null)) {
            copy.writeText("one")
            queue("known", settingsSay = "one")
            assertTrue(pairing.begin())
            assertTrue(AlertPairing(folder.root, phone).settle { stored })
            assertEquals(Owed.NO, pairing.owed())
        }
        assertEquals(listOf("known", "known"), names())
    }

    @Test
    fun `a request under way keeps the mark`() = runBlocking<Unit> {
        val saved = pairing.during({ null }) {
            assertFalse(pairing.settle { null })
            assertEquals(Owed.YES, pairing.owed())
            true
        }
        assertTrue(saved)
        assertEquals(Owed.YES, pairing.owed())
        assertTrue(pairing.settle { "two" })
        assertEquals("two", copy.readText())
    }

    @Test
    fun `saving writes the mark anew`() = runBlocking<Unit> {
        val saved = pairing.during({ null }) {
            queue("first", settingsSay = null)
            assertTrue(pairing.begin())
            queue("second", settingsSay = null)
            true
        }
        assertTrue(saved)
        assertTrue(pairing.settle { "two" })
        assertEquals(listOf("second"), names())
        assertEquals(listOf("second"), sent("two"))
    }

    @Test
    fun `nothing saved, nothing marked`() = runBlocking<Unit> {
        assertFalse(pairing.during({ null }) { false })
        assertEquals(Owed.NO, pairing.owed())
    }

    @Test
    fun `two pairings at the same time`() = runBlocking<Unit> {
        assertTrue(pairing.begin())
        phone.whileListing = {
            phone.whileListing = {}
            assertTrue(pairing.begin())
            queue("known in three", settingsSay = "three")
        }
        assertFalse(pairing.settle { "two" })
        assertTrue(mark.exists())
        assertTrue(pairing.settle { "three" })
        assertEquals(listOf("known in three"), names())
    }

    @Test
    fun `without a folder there is no mark`() {
        assertFalse(AlertPairing(File(folder.root, "not there"), phone).begin())
    }

    @Test
    fun `the job that goes on for another keeps its tag`() {
        val tag = pairing.originOf(null).tag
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
        assertTrue(worker.contains(".addTag(origin.tag)"))
        assertTrue(worker.indexOf("AlertPairing.stepFor(") in 1 until worker.indexOf("when (evaluateAlertGate("))
        val jobs = root.resolve("security/AlertPairing.kt").readText()
        assertTrue(jobs.contains("getWorkInfosByTag(TamperAlertWorker::class.java.name)"))
        assertFalse(jobs.contains("cancelAllWork"))
        assertTrue(root.resolve("FamilyShieldApp.kt").readText().split("settleWaitingAlerts()").size == 5)
    }

    private companion object {
        const val WORKER = "com.familyshield.agent.security.TamperAlertWorker"
    }
}
