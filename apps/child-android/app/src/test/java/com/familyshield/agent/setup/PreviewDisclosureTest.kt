package com.familyshield.agent.setup

import android.content.SharedPreferences
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * ADR-0076 (#1981): a passed notice counts for exactly one disclosure id, and only once it is on disk.
 *
 * Mutants:
 * - `passed` ignores the id, or treats a missing id as passed -> [a tap covers one id only] fails.
 * - `recordPassed` ignores the result of `commit` -> [a write that fails does not count] fails.
 * - Leave out `forget()` after a failed write -> the same row fails.
 * - Let a store that throws escape or count -> [a store that cannot be read means not passed] fails.
 */
class PreviewDisclosureTest {

    @Test
    fun `nothing is passed before a tap, and a tap covers one id only`() {
        val prefs = FakePrefs()
        val disclosure = PreviewDisclosure(prefs)
        for (id in listOf(null, "", "a")) assertFalse("$id", disclosure.passed(id))

        assertTrue(disclosure.recordPassed("a"))
        assertTrue(disclosure.passed("a"))
        // The server names another id after a new pairing, or after consent is withdrawn and given again.
        for (id in listOf("b", null, "")) assertFalse("$id", disclosure.passed(id))
        assertTrue("it survives a restart", PreviewDisclosure(prefs).passed("a"))

        assertTrue(disclosure.recordPassed("b"))
        assertFalse("an older id never counts again", disclosure.passed("a"))
        disclosure.forget()
        assertFalse(disclosure.passed("b"))
    }

    @Test
    fun `a tap without an id from the server does not count`() {
        val prefs = FakePrefs()
        for (id in listOf(null, "")) assertFalse(PreviewDisclosure(prefs).recordPassed(id))
        assertTrue(prefs.values.isEmpty())
    }

    @Test
    fun `a write that fails does not count, now or later`() {
        val prefs = FakePrefs()
        prefs.commits = false
        val disclosure = PreviewDisclosure(prefs)
        assertFalse(disclosure.recordPassed("a"))
        // Android keeps the value in memory after a refused write.
        assertFalse(disclosure.passed("a"))
    }

    @Test
    fun `a store that cannot be read means not passed`() {
        val prefs = FakePrefs()
        val disclosure = PreviewDisclosure(prefs)
        assertTrue(disclosure.recordPassed("a"))
        prefs.broken = true
        assertFalse(disclosure.passed("a"))
        assertFalse(disclosure.recordPassed("a"))
        disclosure.forget()
    }

    /** Like Android's: a write reaches memory first, and `commit` says whether it also reached the disk. */
    private class FakePrefs : SharedPreferences {
        val values = mutableMapOf<String, Any?>()
        var commits = true
        var broken = false

        override fun getAll(): MutableMap<String, *> = values
        override fun getString(key: String, defValue: String?): String? {
            check(!broken) { "store cannot be read" }
            return values[key] as? String ?: defValue
        }
        override fun getStringSet(key: String, defValues: MutableSet<String>?): MutableSet<String>? = defValues
        override fun getInt(key: String, defValue: Int): Int = defValue
        override fun getLong(key: String, defValue: Long): Long = defValue
        override fun getFloat(key: String, defValue: Float): Float = defValue
        override fun getBoolean(key: String, defValue: Boolean): Boolean = defValue
        override fun contains(key: String): Boolean = key in values
        override fun edit(): SharedPreferences.Editor {
            check(!broken) { "store cannot be opened" }
            return Editor()
        }
        override fun registerOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun unregisterOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit

        private inner class Editor : SharedPreferences.Editor {
            private val pending = mutableListOf<() -> Unit>()
            override fun putString(key: String, value: String?) = apply { pending += { values[key] = value } }
            override fun remove(key: String) = apply { pending += { values.remove(key) } }
            override fun clear() = apply { pending += { values.clear() } }
            override fun putStringSet(key: String, values: MutableSet<String>?) = this
            override fun putInt(key: String, value: Int) = this
            override fun putLong(key: String, value: Long) = this
            override fun putFloat(key: String, value: Float) = this
            override fun putBoolean(key: String, value: Boolean) = this
            override fun commit(): Boolean {
                pending.forEach { it() }
                return commits
            }
            override fun apply() {
                commit()
            }
        }
    }
}
