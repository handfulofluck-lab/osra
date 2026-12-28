package com.familyshield.agent.security

import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import java.util.Collections
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * The PIN page, a PIN from the Parent app, the check of a PIN and the removal of the phone share one lock.
 *
 * A row does not hope for bad luck: right after a chosen read of the stored PIN another thread does its work, and the
 * first one goes on 300 ms later. With the lock the other has to wait; without it, it lands in the middle.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class ParentPinStoreOneLockTest {
    private val prefs = RuntimeEnvironment.getApplication().getSharedPreferences("one_lock", Context.MODE_PRIVATE)
    private val marker = object : ParentPinMarkerStore {
        private val kept = InMemoryParentPinMarkerStore()
        override fun markPinSetCommitted(deviceId: String?) = kept.markPinSetCommitted(deviceId)
        override fun clearCommitted() = kept.clearCommitted()
        override fun readMarker() = kept.readMarker().also { if (afterMarker) { afterMarker = false; startOther() } }
    }
    private var afterMarker = false

    /** Made beforehand: the hash takes long enough on a slow machine for the row to miss its moment. */
    private val newHash = ParentPin.hash("4729")
    private var reads = 0
    private var at = 0
    private var other: Thread? = null
    private var work: () -> Unit = {}
    private val pins = store()

    private fun store() = ParentPinStore(secureStore(), marker) { false }

    private fun stored(): String? = prefs.getString(SecureStore.KEY_PARENT_PIN, null)

    /** Runs [first], with [second] on another thread after the [read]th time the stored PIN is read. */
    private fun during(read: Int, second: () -> Unit, first: () -> Unit) {
        reads = 0; at = read; work = second; other = null
        first()
        at = 0
        val ran = other
        if (ran == null) second() else ran.join()
    }

    private fun afterRead() {
        if (at == 0 || ++reads != at) return
        at = 0
        startOther()
    }

    private fun startOther() { other = thread { work() }.also { it.join(300) } }

    private fun reset(id: String = "c1", paired: () -> Boolean = { true }) =
        pins.setPrehashed(newHash, id, 1_000L, paired)

    private fun empty() { prefs.edit().clear().commit(); marker.clearCommitted() }

    @Test
    fun `the page on the phone saves only the first PIN`() {
        assertEquals(ParentPinStore.SetPrehashedResult.STORED, reset())
        assertEquals(ParentPinStore.SetFirstResult.ALREADY_SET, pins.setFirst("583921", "dev-A"))
        assertTrue("the parent's PIN stays", pins.verify("4729"))
        assertFalse(pins.verify("583921"))
    }

    @Test
    fun `a PIN from the Parent app that arrives while the page saves stays, also after a restart`() {
        for (read in 1..4) {
            empty()
            during(read, { reset() }) { pins.setFirst("583921", "dev-A") }
            val restarted = store()
            assertTrue("read $read", restarted.verify("4729"))
            assertEquals(ParentPinStore.SetFirstResult.ALREADY_SET, restarted.setFirst("583921", "dev-A"))
        }
    }

    /** The last look before the page writes is at the marker. */
    @Test
    fun `a PIN from the Parent app that arrives right before the page writes stays`() {
        afterMarker = true
        val order = Collections.synchronizedList(mutableListOf<String>())
        work = { order += "reset ${reset()}" }
        val page = pins.setFirst("583921", "dev-A")
        order += "page $page"
        checkNotNull(other) { "the reset never started" }.join()
        println("after the page's last look: $order")
        assertTrue(pins.verify("4729"))
        assertFalse(pins.verify("583921"))
    }

    @Test
    fun `the page saves a first PIN, and nothing over a PIN that cannot be read`() {
        assertTrue(marker.markPinSetCommitted("dev-A"))
        assertEquals("a PIN was set and is gone", ParentPinStore.SetFirstResult.UNREADABLE, pins.setFirst("583921", "dev-A"))
        assertNull(stored())
        empty()
        assertEquals(ParentPinStore.SetFirstResult.SAVED, pins.setFirst("583921", "dev-A"))
        assertTrue(pins.verify("583921"))
    }

    @Test
    fun `an old PIN in its old form does not come back over a new one`() {
        val typed = "\u0664\u0667\u0662\u0661"
        for (read in 1..2) {
            empty()
            prefs.edit().putString(SecureStore.KEY_PARENT_PIN, ParentPin.hashAsTyped(typed)).commit()
            during(read, { reset() }) { assertTrue(pins.verify(typed)) }
            assertTrue("read $read", pins.verify("4729"))
            assertFalse("read $read", pins.verify(typed))
        }
        empty()
        prefs.edit().putString(SecureStore.KEY_PARENT_PIN, ParentPin.hashAsTyped(typed)).commit()
        assertTrue(pins.verify(typed))
        assertTrue("alone it is still brought to the new form", pins.verify("4721"))
    }

    @Test
    fun `no PIN is left on a removed phone, whichever comes first`() {
        for (read in 1..2) {
            empty()
            val paired = AtomicBoolean(true)
            during(read, { paired.set(false); assertTrue(pins.clear()) }) { reset(paired = paired::get) }
            assertNull("read $read", stored())
        }
        assertTrue(pins.clear())
        assertEquals("after the removal", ParentPinStore.SetPrehashedResult.WRITE_FAILED, reset { false })
        assertNull(stored())
    }

    private fun secureStore(): SecureStore {
        val watched = object : SharedPreferences by prefs {
            override fun getString(key: String?, defValue: String?): String? {
                val value = prefs.getString(key, defValue)
                if (key == SecureStore.KEY_PARENT_PIN) afterRead()
                return value
            }
        }
        return SecureStore(
            openerFactory = {
                SecureStoreOpener<SharedPreferences>(
                    openEncrypted = { watched },
                    openPlain = { RuntimeEnvironment.getApplication().getSharedPreferences("one_lock_plain", Context.MODE_PRIVATE) },
                    empty = { throw AssertionError("the encrypted store opens") },
                    deleteFile = { },
                    entries = { emptyMap() },
                    contains = { from, key -> from.contains(key) },
                    putAll = { _, _ -> true },
                    log = { _, _ -> },
                )
            },
        )
    }
}
