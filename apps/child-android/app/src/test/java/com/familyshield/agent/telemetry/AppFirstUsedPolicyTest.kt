package com.familyshield.agent.telemetry

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1066 part B: the first foreground use of a package we have never seen is news exactly once.
 * Each row is a mutant of [AppFirstUsedPolicy].
 */
class AppFirstUsedPolicyTest {

    private val self = "com.familyshield.agent"

    @Test
    fun `an unseen package alerts once the inventory is seeded`() {
        assertEquals(
            AppFirstUsedPolicy.FirstUseAction.ALERT,
            AppFirstUsedPolicy.decide("com.example.chat", self, seeded = true, alreadySeen = false, launchable = true),
        )
    }

    @Test
    fun `the same package never alerts twice`() {
        // The "once, ever" rule: the caller adds the package after an accepted post, so the next use
        // is already seen. Without this the parent gets a page on every app switch.
        assertEquals(
            AppFirstUsedPolicy.FirstUseAction.IGNORE,
            AppFirstUsedPolicy.decide("com.example.chat", self, seeded = true, alreadySeen = true, launchable = true),
        )
    }

    @Test
    fun `nothing alerts before the install inventory is seeded`() {
        // Mutant: infer "seen" from what the agent has observed. Before the seed everything looks new,
        // so the first tick after pairing would page the parent about the launcher and Settings.
        assertEquals(
            AppFirstUsedPolicy.FirstUseAction.IGNORE,
            AppFirstUsedPolicy.decide("com.android.settings", self, seeded = false, alreadySeen = false, launchable = true),
        )
    }

    @Test
    fun `our own package and a blank id are ignored`() {
        assertEquals(
            AppFirstUsedPolicy.FirstUseAction.IGNORE,
            AppFirstUsedPolicy.decide(self, self, seeded = true, alreadySeen = false, launchable = true),
        )
        assertEquals(
            AppFirstUsedPolicy.FirstUseAction.IGNORE,
            AppFirstUsedPolicy.decide("   ", self, seeded = true, alreadySeen = false, launchable = true),
        )
    }

    @Test
    fun `the seed is the installed inventory minus our own package and blanks`() {
        val seed = AppFirstUsedPolicy.seedSet(
            listOf("com.example.chat", "com.example.maps", "com.example.chat", self, "", "  "),
            self,
        )
        assertEquals(setOf("com.example.chat", "com.example.maps"), seed)
        assertTrue("our own package is never seeded", self !in seed)
    }

    @Test
    fun `a foreground surface with no launcher entry is remembered silently, not alerted`() {
        // Fable QA 7626097326 / ADR-0021: the permission dialog, the share sheet, the package installer and
        // OEM overlays come to the front without a launcher entry. The seed cannot see them
        // (`getInstalledPackages(0)` is launcher-visible), so without this rule the first OTA after pairing
        // would page the parent about system screens, with no app name to show.
        assertEquals(
            AppFirstUsedPolicy.FirstUseAction.REMEMBER_SILENTLY,
            AppFirstUsedPolicy.decide(
                "com.google.android.permissioncontroller",
                self,
                seeded = true,
                alreadySeen = false,
                launchable = false,
            ),
        )
        // They are remembered, so seeing the same surface again is not news either.
        assertEquals(
            AppFirstUsedPolicy.FirstUseAction.IGNORE,
            AppFirstUsedPolicy.decide(
                "com.google.android.permissioncontroller",
                self,
                seeded = true,
                alreadySeen = true,
                launchable = false,
            ),
        )
        // And an app the child can actually open still alerts: the rule must not silence the feature.
        assertEquals(
            AppFirstUsedPolicy.FirstUseAction.ALERT,
            AppFirstUsedPolicy.decide("com.example.chat", self, seeded = true, alreadySeen = false, launchable = true),
        )
    }

    @Test
    fun `before the seed nothing is remembered silently either`() {
        // Mutant: remember silently regardless of the seed. That would permanently silence a package the
        // child opens before the inventory lands, which is the opposite failure to a false alert.
        assertEquals(
            AppFirstUsedPolicy.FirstUseAction.IGNORE,
            AppFirstUsedPolicy.decide(
                "com.google.android.permissioncontroller",
                self,
                seeded = false,
                alreadySeen = false,
                launchable = false,
            ),
        )
    }

    @Test
    fun `a launcher intent decides launchability, null does not`() {
        assertTrue(AppFirstUsedPolicy.isLaunchable(Any()))
        assertFalse(AppFirstUsedPolicy.isLaunchable(null))
    }

    @Test
    fun `one package has one key, whatever the moment`() {
        // A retried POST and a reinstall land on the same row: the issue asks for one alert per app.
        assertEquals(
            AppFirstUsedPolicy.dedupeKey("com.example.chat"),
            AppFirstUsedPolicy.dedupeKey("com.example.chat"),
        )
        assertNotEquals(
            AppFirstUsedPolicy.dedupeKey("com.example.chat"),
            AppFirstUsedPolicy.dedupeKey("com.example.maps"),
        )
    }
}
