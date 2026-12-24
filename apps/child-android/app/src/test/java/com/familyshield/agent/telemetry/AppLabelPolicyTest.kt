package com.familyshield.agent.telemetry

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * #1066 E, Neon's adcfca98 finding 2: `{app}` is the app's label or the NoName sentence, never the
 * package id. Each row is a mutant of [AppLabelPolicy].
 */
class AppLabelPolicyTest {

    private val pkg = "com.example.maps"

    @Test
    fun `a real label is sent as-is`() {
        assertEquals("Maps", AppLabelPolicy.labelOrNull("Maps", pkg))
    }

    @Test
    fun `a label equal to the package id is not a label`() {
        // `getApplicationLabel` returns the package id for an APK with no android:label. Sending it would
        // put the id where the parent reads an app name and defeat the server's NoName sentence.
        assertNull(AppLabelPolicy.labelOrNull(pkg, pkg))
        assertNull(AppLabelPolicy.labelOrNull("  $pkg  ", pkg))
        assertNull(AppLabelPolicy.labelOrNull(pkg.uppercase(), pkg))
    }

    @Test
    fun `a blank or missing label is not a label`() {
        assertNull(AppLabelPolicy.labelOrNull(null, pkg))
        assertNull(AppLabelPolicy.labelOrNull("", pkg))
        assertNull(AppLabelPolicy.labelOrNull("   ", pkg))
    }

    @Test
    fun `a label that merely contains the package id is kept`() {
        // Only an exact match is a placeholder; a genuine label may mention the package in other ways.
        assertEquals("Maps (com.example.maps)", AppLabelPolicy.labelOrNull("Maps (com.example.maps)", pkg))
    }
}
