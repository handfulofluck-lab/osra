package com.familyshield.agent.commands

import android.app.Application
import android.content.Context
import com.familyshield.agent.enforcement.PinOpenStore
import com.familyshield.agent.enforcement.PinOpenStore.Report
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.PinRelockDto
import com.familyshield.agent.network.dto.PinUnlockDto
import java.io.File
import java.io.IOException
import kotlinx.coroutines.runBlocking
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import retrofit2.Response

/** osra#2024 and osra#2248: what the server hears about the PIN, in which order, and what waits until it has heard it. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class PinReportsTest {

    private val context: Context get() = RuntimeEnvironment.getApplication()
    private val sent = mutableListOf<Any>()

    /** The next answers; an exception stands for no network. After the last one the server takes everything. */
    private val answers = ArrayDeque<Any>()

    private fun answer(body: Any): Response<Unit> {
        val next = answers.removeFirstOrNull() ?: 204
        if (next is IOException) throw next
        sent += body
        val code = next as Int
        return if (code < 300) Response.success(code, Unit) else Response.error(code, "{}".toResponseBody())
    }

    private val api = object : ApiService by Mockito.mock(ApiService::class.java) {
        override suspend fun postPinUnlock(deviceId: String, body: PinUnlockDto) = answer(body)
        override suspend fun postPinRelock(deviceId: String, body: PinRelockDto) = answer(body)
    }
    private val reports = PinReports(context, api)
    private val unlock = Report("a", atElapsedMs = 0L, bootCount = null, openMinutes = 15)
    private val relock = Report("a", atElapsedMs = 0L, bootCount = null, locked = true)

    private fun wait(vararg waiting: Report) = waiting.forEach { assertTrue(PinOpenStore.finish(context, it)) }
    private fun flush() = runBlocking { reports.flush("phone") }

    /** Breaks if the end goes first: the server would drop it and show the phone open for ever. */
    @Test
    fun `the unlock goes first, then the end, and both only once`() {
        wait(unlock, relock)
        flush()
        flush()
        assertEquals(listOf(PinUnlockDto("a", null, 15), PinRelockDto("a", null, true)), sent)
        assertTrue(PinOpenStore.reports(context).isEmpty())
    }

    /** Breaks if a waiting report is lost, or if the end overtakes it. */
    @Test
    fun `without network or with a pause both wait in order`() {
        wait(unlock, relock)
        for (refusal in listOf(IOException("offline"), 500, 401, 428)) {
            answers.add(refusal)
            sent.clear()
            flush()
            assertEquals("$refusal", listOf(unlock, relock), PinOpenStore.reports(context))
            assertTrue("$refusal", sent.none { it is PinRelockDto })
        }
    }

    /** Breaks if one report the server never takes keeps every Lock away. */
    @Test
    fun `a report refused for good is dropped`() {
        for (refusal in listOf(400, 404)) {
            wait(unlock)
            answers.add(refusal)
            flush()
            assertTrue("$refusal", PinOpenStore.reports(context).isEmpty())
        }
    }

    /** Breaks if an older Lock locks the phone the parent has just opened, or if Unlock, SOS or Ring have to wait. */
    @Test
    fun `only closing commands wait, and only for the unlock report`() {
        assertFalse(reports.holds("lock"))
        wait(relock)
        assertFalse(reports.holds("lock"))
        wait(unlock)
        for (type in listOf("lock", "pause", "pause_internet")) assertTrue(type, reports.holds(type))
        for (type in listOf("unlock", "resume", "resume_internet", "ring", "sos_clear", "locate_now")) assertFalse(type, reports.holds(type))
    }

    /** Breaks if an unreadable list throws in every poll, or if a new family gets the old one's reports. */
    @Test
    fun `a damaged list is empty, and a new pairing starts with nothing`() {
        context.getSharedPreferences("osra_pin_open", Context.MODE_PRIVATE).edit().putString("reports", "?").commit()
        assertTrue(PinOpenStore.reports(context).isEmpty())
        wait(unlock)
        PinOpenStore.clear(context)
        assertTrue(PinOpenStore.reports(context).isEmpty())
        for (file in listOf("data/AgentSettings.kt", "network/DeviceUnlinker.kt")) {
            assertTrue(file, source("java/com/familyshield/agent/$file").contains("PinOpenStore.clear(context)"))
        }
    }

    /** Breaks if the phone asks for commands before the server knows of the PIN, or takes a held Lock anyway. */
    @Test
    fun `both polls check the time, report, and only then ask for commands`() {
        val poller = source("java/com/familyshield/agent/commands/CommandPoller.kt")
        val fetch = poller.substringAfter("suspend fun fetchCommands(").substringBefore("\n    }")
        val order = listOf("lockIfOver()", "pinReports.flush(deviceId)", "api.getCommandsWithCadence(").map(fetch::indexOf)
        assertTrue("$order", order.all { it >= 0 } && order == order.sorted())
        assertTrue(poller.substringAfter("suspend fun runnable(").substringBefore("\n    }").contains("pinReports.holds(it.type)"))
        val service = source("java/com/familyshield/agent/services/LocationService.kt")
        assertTrue(service.contains("commandPoller.fetchCommands(deviceId)") && service.contains("commandPoller.runnable("))
    }

    /** Breaks if the closed screen loses the button or shows it without a PIN, or if its gate opens in another task. */
    @Test
    fun `the closed screen offers the PIN below SOS and only when one is set`() {
        val lock = source("java/com/familyshield/agent/commands/LockActivity.kt")
        assertTrue(lock.contains("onParentPin = if (parentPinSet.value) ::openParentPin else null"))
        val page = lock.substringAfter("private fun OverlayScreen(")
        assertTrue(page.indexOf("R.string.c02_send_sos_row") in 0 until page.indexOf("R.string.pin_unlock"))
        val gate = source("AndroidManifest.xml").substringAfter("\".security.LockPinActivity\"").substringBefore("/>")
        for (needed in listOf("android:exported=\"false\"", "android:taskAffinity=\"\"", "android:resizeableActivity=\"false\"")) {
            assertTrue(needed, gate.contains(needed))
        }
        for (dir in listOf("values", "values-ar", "values-fr", "values-in", "values-ms", "values-tr", "values-ur")) {
            val texts = source("res/$dir/strings.xml")
            for (name in listOf("pin_unlock", "pin_open_title", "pin_open_note", "pin_open_15_minutes", "pin_open_1_hour", "pin_open_until_locked")) {
                assertTrue("$dir $name", texts.contains("name=\"$name\""))
            }
        }
    }

    /** `waitedMs` after a restart is left out, never 0. */
    @Test
    fun `a report from before a restart has no waiting time`() {
        wait(unlock.copy(bootCount = 1))
        flush()
        assertNull((sent.single() as PinUnlockDto).waitedMs)
    }

    private fun source(name: String): String {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val file = File(dir, "app/src/main/$name")
            if (file.isFile) return file.readText().replace("\r\n", "\n")
            dir = dir.parentFile
        }
        throw AssertionError(name)
    }
}
