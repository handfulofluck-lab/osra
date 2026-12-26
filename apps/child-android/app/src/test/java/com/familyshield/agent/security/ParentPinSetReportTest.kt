package com.familyshield.agent.security

import android.app.Application
import android.content.Context
import com.familyshield.agent.network.dto.AlertDto
import com.familyshield.agent.setup.PairingClassifier
import com.familyshield.agent.setup.PairingDecision
import com.familyshield.agent.setup.PairingLifecycleState
import com.familyshield.agent.setup.PairingSnapshot
import java.io.File
import kotlinx.coroutines.runBlocking
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import retrofit2.HttpException
import retrofit2.Response

/** The parents are told when the first parent PIN is set after the pairing. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class ParentPinSetReportTest {
    private val context: Context get() = RuntimeEnvironment.getApplication()
    private val base = PairingClassifier.classify(PairingSnapshot(initialized = false, settingsReadable = true, secureReadable = true))
    private val paired: PairingDecision = base.copy(state = PairingLifecycleState.PAIRED, canSignAndUpload = true)
    private val sent = mutableListOf<AlertDto>()

    private fun step(
        decision: PairingDecision = paired,
        deviceId: String? = "dev-A",
        pin: ParentPinStatus = ParentPinStatus.SET,
    ) = ParentPinSetReport.step(ParentPinSetReport.Note("dev-A", "id-1"), decision, deviceId, pin)

    private fun deliver(step: ParentPinSetReport.Step = ParentPinSetReport.Step.SEND, answer: () -> Unit = {}) = runBlocking {
        ParentPinSetReport.deliver(context, { step }, { "child-A" }, { sent += it; answer() })
    }

    private fun refused(code: Int): () -> Unit = { throw HttpException(Response.error<Unit>(code, "".toResponseBody())) }

    @Test
    fun `sent only with the PIN saved, and only for the same pairing`() {
        assertEquals(ParentPinSetReport.Step.SEND, step())
        assertEquals("no PIN was saved", ParentPinSetReport.Step.DROP, step(pin = ParentPinStatus.CONFIRMED_ABSENT))
        assertEquals("paired again", ParentPinSetReport.Step.DROP, step(deviceId = "dev-B"))
        assertEquals("removed", ParentPinSetReport.Step.DROP, step(base.copy(state = PairingLifecycleState.UNPAIRED), deviceId = null))
    }

    @Test
    fun `kept while anything cannot be read`() {
        val unreadable = base.copy(state = PairingLifecycleState.TEMPORARILY_UNAVAILABLE, canSignAndUpload = false)
        assertEquals(ParentPinSetReport.Step.WAIT, step(unreadable))
        assertEquals(ParentPinSetReport.Step.WAIT, step(deviceId = null))
        assertEquals(ParentPinSetReport.Step.WAIT, step(pin = ParentPinStatus.UNVERIFIABLE))
        assertNotNull(ParentPinSetReport.prepare(context, "dev-A"))
        assertFalse(deliver(ParentPinSetReport.Step.WAIT))
        assertNotNull(ParentPinSetReport.note(context))
        assertTrue(sent.isEmpty())
    }

    @Test
    fun `one alert, also when the answer is lost`() {
        assertNotNull(ParentPinSetReport.prepare(context, "dev-A"))
        assertFalse("offline", deliver { throw java.io.IOException() })
        assertFalse("the server is busy", deliver(answer = refused(503)))
        assertFalse("the token is being renewed", deliver(answer = refused(401)))
        assertTrue(deliver())
        assertEquals("the server counts these as one", 1, sent.map { it.dedupeKey }.distinct().size)
        assertEquals(4, sent.size)
        assertTrue("nothing is left", deliver())
        assertEquals(4, sent.size)

        assertNotNull(ParentPinSetReport.prepare(context, "dev-A"))
        deliver()
        assertNotEquals("another PIN is another alert", sent.first().dedupeKey, sent.last().dedupeKey)
    }

    @Test
    fun `a report the server calls wrong is not repeated for ever`() {
        assertNotNull(ParentPinSetReport.prepare(context, "dev-A"))
        assertTrue(deliver(answer = refused(400)))
        assertNull(ParentPinSetReport.note(context))
    }

    @Test
    fun `a try that ran before the PIN was there - the same note goes out`() {
        val note = ParentPinSetReport.prepare(context, "dev-A")!!
        assertTrue(deliver(ParentPinSetReport.Step.DROP))
        assertNull(ParentPinSetReport.note(context))
        ParentPinSetReport.keep(context, note)
        assertTrue(deliver())
        assertEquals(ParentPinSetReport.alert("child-A", note), sent.single())
    }

    @Test
    fun `a try that sent it before the page went on - the server still counts one alert`() {
        val note = ParentPinSetReport.prepare(context, "dev-A")!!
        assertTrue(deliver())
        ParentPinSetReport.keep(context, note)
        assertTrue(deliver())
        assertEquals(1, sent.map { it.dedupeKey }.distinct().size)
        assertNull(ParentPinSetReport.note(context))
    }

    @Test
    fun `without a phone there is no note`() {
        assertNull(ParentPinSetReport.prepare(context, " "))
        assertNull(ParentPinSetReport.note(context))
    }

    @Test
    fun `a newer note survives an older try`() {
        assertNotNull(ParentPinSetReport.prepare(context, "dev-A"))
        deliver { ParentPinSetReport.prepare(context, "dev-A") }
        assertNotNull(ParentPinSetReport.note(context))
    }

    @Test
    fun `the alert names the phone and nothing about the PIN`() {
        assertNotNull(ParentPinSetReport.prepare(context, "dev-A"))
        deliver()
        val alert = sent.single()
        assertEquals("tamper", alert.category)
        assertEquals("child-A", alert.childId)
        assertEquals("dev-A", alert.deviceId)
        assertEquals(mapOf("type" to "parent_pin_set"), alert.metadata)
    }

    /** The PIN page itself needs the whole app, so its order is read from the source. */
    @Test
    fun `the note comes before the PIN, and only the visit that paired is left out`() {
        val root = File("src/main/java/com/familyshield/agent").takeIf { it.isDirectory } ?: File("app/src/main/java/com/familyshield/agent")
        val page = File(root, "setup/PairingActivity.kt").readText()
        assertTrue(page.contains("val tellParents = !pairedInThisVisit"))
        assertTrue("without the note there is no PIN", page.contains("(!tellParents || note != null) &&"))
        assertTrue("the same note goes back", page.contains("note?.let { ParentPinSetReport.saved(this@PairingActivity, it) }"))
        val order = listOf("ParentPinSetReport.prepare(", "pinStore.set(p, deviceId)", "ParentPinSetReport.discard(", "ParentPinSetReport.saved(")
        val at = order.map { page.indexOf(it) }
        assertTrue(at.toString(), at.all { it > 0 } && at == at.sorted())
        assertEquals("one place saves a PIN", 1, Regex("""pinStore\.set\(""").findAll(page).count())

        val stop = page.substringAfter("override fun onStop()").substringBefore("override fun onSaveInstanceState")
        assertTrue("leaving the page ends the visit", stop.contains("pairedInThisVisit = false"))
        assertTrue(page.contains("if (isChangingConfigurations) outState.putBoolean(KEY_PAIRED_IN_THIS_VISIT"))
        assertEquals("only a saved pairing begins one", 1, Regex("""pairedInThisVisit = lifecycle""").findAll(page).count())
        assertTrue(File(root, "FamilyShieldApp.kt").readText().contains("ParentPinSetReport.enqueue(this@FamilyShieldApp)"))
    }
}
