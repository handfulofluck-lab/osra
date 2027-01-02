package com.familyshield.agent.setup

import com.familyshield.agent.R
import com.familyshield.agent.social.MonitoredApps
import com.familyshield.agent.social.PreviewApps
import com.familyshield.agent.ui.disclosure.disclosureFooterScrolls
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * ADR-0021 decision 6 (#442): no route reaches Accessibility settings, the location prompts or the VPN consent
 * without the disclosure, and only its Agree button counts as a yes.
 *
 * Mutants:
 * - `DisclosureTopic.agreed` ignores `resultOk` -> [only an OK result that names its topic is an agreement] fails.
 * - Map ACCESSIBILITY, USAGE_ACCESS, LOCATION or WEB_FILTER to null in `forGrant` -> [the four sensitive grants...] fails.
 * - Put `launchVpnConsent(prepare)`, `launchAccessibilitySettings(...)` or `requestLocationPermission()` back on a
 *   button in `PairingActivity` -> [the setup screen opens Android's screens only after an agreement] fails.
 * - Call `openAfterAgreement` from anywhere but the disclosure result -> the same row fails.
 * - Make the block screen's Reconnect call `reconnectFilter` directly -> [the block screen's Reconnect...] fails.
 * - Open an Accessibility, VPN or background-location prompt from a new file -> [no other file...] fails.
 * - Drop the app names, a paragraph or their order from MESSAGE_PREVIEWS -> [the message preview text...] fails.
 * - Set RESULT_OK in Not now, or remember an agreement -> [the screen answers yes only from Agree...] fails.
 */
class DisclosureTest {
    private val main = locate("src/main/java/com/familyshield/agent")
    private val pairing = File(main, "setup/PairingActivity.kt").readText().replace("\r\n", "\n")
    private val block = File(main, "enforcement/BlockActivity.kt").readText().replace("\r\n", "\n")
    private val screen = File(main, "setup/DisclosureActivity.kt").readText().replace("\r\n", "\n")

    @Test
    fun `only an OK result that names its topic is an agreement`() {
        for (topic in DisclosureTopic.values()) {
            assertEquals(topic, DisclosureTopic.agreed(resultOk = true, topicName = topic.name))
            assertNull("Not now and Back", DisclosureTopic.agreed(resultOk = false, topicName = topic.name))
        }
        assertNull(DisclosureTopic.agreed(resultOk = true, topicName = null))
        assertNull(DisclosureTopic.agreed(resultOk = true, topicName = "SOMETHING_ELSE"))
    }

    @Test
    fun `the four sensitive grants have a disclosure and the others do not`() {
        val withDisclosure = OnboardingPolicy.Grant.values()
            .mapNotNull { grant -> DisclosureTopic.forGrant(grant)?.let { grant to it } }.toMap()
        assertEquals(
            mapOf(
                OnboardingPolicy.Grant.ACCESSIBILITY to DisclosureTopic.ACCESSIBILITY,
                OnboardingPolicy.Grant.USAGE_ACCESS to DisclosureTopic.APP_INFO,
                OnboardingPolicy.Grant.LOCATION to DisclosureTopic.LOCATION,
                OnboardingPolicy.Grant.WEB_FILTER to DisclosureTopic.WEB_FILTER,
            ),
            withDisclosure,
        )
    }

    @Test
    fun `Not now goes from the step to the setup list and leaves other screens alone`() {
        assertEquals(GuidedStage.CHECKLIST, DisclosureTopic.stageAfterNotNow(GuidedStage.PERMISSION_STEP))
        for (stage in GuidedStage.values().filter { it != GuidedStage.PERMISSION_STEP }) {
            assertEquals(stage, DisclosureTopic.stageAfterNotNow(stage))
        }
        assertNull(DisclosureTopic.stageAfterNotNow(null))
    }

    @Test
    fun `the setup screen opens Android's screens only after an agreement`() {
        val agreed = body(pairing, "private fun openAfterAgreement(")
        val rest = pairing.replace(agreed, "")
        for (call in listOf("launchVpnConsent(", "launchAccessibilitySettings", "requestLocationPermission(")) {
            assertTrue(call, agreed.contains(call))
            val outside = rest.lines().filter { call in it && "private fun " !in it && !it.trimStart().startsWith("*") }
            assertEquals("$call outside openAfterAgreement", emptyList<String>(), outside)
        }
        // The one exception: background location is the second half of the location prompt that was just agreed to.
        val location = pairing.substringAfter("private val locationPermissionLauncher =")
            .substringBefore("private val backgroundLocationLauncher =")
        assertTrue(location.contains("launchBackgroundLocationPermission()"))
        assertEquals(1, Regex("launchBackgroundLocationPermission\\(\\)\\n").findAll(rest.replace("private fun launchBackgroundLocationPermission()", "")).count())

        assertEquals("called from the disclosure result only", 1, Regex("(?<!fun )openAfterAgreement\\(").findAll(pairing).count())
        val result = pairing.substringAfter("private val disclosureLauncher =").substringBefore("private fun requestDisclosure(")
        assertTrue(Regex("if \\(agreed != null\\) \\{\\s*whenResumed \\{ openAfterAgreement\\(agreed\\) \\}").containsMatchIn(result))
    }

    @Test
    fun `every button asks through the disclosure`() {
        val trigger = body(pairing, "private fun triggerGrant(")
        assertTrue(trigger.indexOf("DisclosureTopic.forGrant(g)") in 0 until trigger.indexOf("when (g)"))
        val filter = body(pairing, "private fun webFilterLine(")
        assertEquals("set up and reconnect", 2, Regex("requestDisclosure\\(DisclosureTopic.WEB_FILTER\\)").findAll(filter).count())
        assertFalse(filter.contains("FilterVpnService.start("))
        assertTrue(body(pairing, "private fun onLocationStatusAction(").contains("requestDisclosure(DisclosureTopic.LOCATION)"))
        assertTrue(
            pairing.substringAfter("R.string.status_open_accessibility").take(200)
                .contains("requestDisclosure(DisclosureTopic.ACCESSIBILITY)"),
        )
    }

    @Test
    fun `the block screen's Reconnect asks through the disclosure`() {
        assertTrue(block.contains("onReconnect = { disclosure.launch(DisclosureTopic.WEB_FILTER) }"))
        assertTrue(block.contains("if (agreed == DisclosureTopic.WEB_FILTER) reconnectFilter()"))
        assertEquals(1, Regex("(?<!fun )reconnectFilter\\b").findAll(block).count())
    }

    @Test
    fun `no other file opens one of these screens`() {
        val openers = Regex(
            "ACTION_ACCESSIBILITY_SETTINGS|ACCESSIBILITY_DETAILS_SETTINGS|onsentLauncher\\.launch|vpnConsent\\.launch|" +
                "ocationLauncher\\.launch|ocationPermissionLauncher\\.launch|fixIntent\\(OnboardingPolicy\\.Grant\\.ACCESSIBILITY",
        )
        val sources = listOf("src/main", "src/full", "src/play").flatMap { locate(it).walkTopDown().toList() }
            .filter { it.extension == "kt" }
        assertTrue(sources.size > 100)
        assertEquals(
            setOf("AccessibilitySettingsIntent.kt", "BlockActivity.kt", "PairingActivity.kt"),
            sources.filter { openers.containsMatchIn(it.readText()) }.map { it.name }.toSet(),
        )
        assertEquals(
            "VpnService.prepare returns the consent dialog",
            setOf("BlockActivity.kt", "GrantChecks.kt", "PairingActivity.kt"),
            sources.filter { Regex("VpnService\\.prepare\\(").containsMatchIn(it.readText()) }.map { it.name }.toSet(),
        )
    }

    @Test
    fun `the screen answers yes only from Agree, stores nothing and is not exported`() {
        assertEquals(1, Regex("setResult\\(RESULT_OK").findAll(screen).count())
        assertTrue(screen.substringAfter("onAgree = {").substringBefore("onNotNow").contains("setResult(RESULT_OK"))
        assertTrue(screen.contains("onNotNow = { finish() }"))
        // Nothing remembered means it shows again after a restart.
        for (store in listOf("SharedPreferences", "DataStore", "AgentSettings")) assertFalse(store, screen.contains(store))
        val manifest = locate("src/main/AndroidManifest.xml").readText()
        val entry = manifest.substringAfter("android:name=\".setup.DisclosureActivity\"").substringBefore("/>")
        assertTrue(entry.contains("android:exported=\"false\""))
    }

    @Test
    fun `the Accessibility text names screen text, then searches, and what the parent sees (#442, #1068)`() {
        assertEquals(
            listOf(
                R.string.disclosure_accessibility_point_apps,
                R.string.disclosure_accessibility_point_settings,
                R.string.disclosure_accessibility_point_web,
                R.string.disclosure_accessibility_point_text,
                R.string.disclosure_accessibility_point_search,
            ) + EditionDisclosurePoints.accessibility,
            DisclosureTopic.ACCESSIBILITY.pointRes,
        )
        val strings = locate("src/main/res/values/strings.xml").readText()
        fun english(key: String) = strings.substringAfter("name=\"$key\">").substringBefore("</string>")
        val facts = mapOf(
            "disclosure_accessibility_point_apps" to listOf("time spent are sent to OSRA"),
            "disclosure_accessibility_point_text" to
                listOf("text on the screen", "chat, social and video apps", "video titles", "sent to OSRA"),
            "disclosure_accessibility_point_search" to listOf("browsers", "YouTube", "sent to OSRA"),
            "disclosure_accessibility_closing" to listOf("name or number", "not hidden", "preview of each search", "even harmless ones"),
        )
        for ((key, words) in facts) for (word in words) assertTrue("$key: $word", english(key).contains(word))
        // MonitoredApps lists no AI app, and these switches start on, so neither claim may come back.
        val all = facts.keys.joinToString(" ") { english(it) }
        for (claim in listOf("AI apps", "your parent chose")) assertFalse(claim, all.contains(claim))
    }

    @Test
    fun `the message preview text has every settled line, names every app and leaves the held lines out (#1981)`() {
        val topic = DisclosureTopic.MESSAGE_PREVIEWS
        assertEquals(R.string.disclosure_preview_what, topic.introRes)
        assertEquals(R.array.preview_app_names, topic.namesRes)
        assertEquals(
            listOf(R.string.disclosure_preview_why, R.string.disclosure_preview_exclusions, R.string.disclosure_preview_control),
            topic.paragraphRes,
        )
        val strings = locate("src/main/res/values/strings.xml").readText()
        fun english(key: String) = strings.substringAfter("name=\"$key\">").substringBefore("</string>")
        assertTrue(english("disclosure_preview_why").contains("name or number when shown, and this is not masked"))
        // The words match the legal text. There is no switch of its own, so no line may say that a parent turns it on.
        assertTrue(english("disclosure_preview_what").contains("from supported apps that are switched on"))
        assertTrue(english("disclosure_preview_why").endsWith("Other previews are not kept after the check."))
        val agree = english("disclosure_agree")
        for (words in listOf("This is optional.", "only after someone taps \\\"$agree\\\" on this phone and allows notification access", "switched on when your parent gives consent")) {
            assertTrue(words, english("disclosure_preview_control").contains(words))
        }
        for (claim in listOf("turns this on", "starts off")) assertFalse(claim, strings.lines().any { "disclosure_preview" in it && claim in it })
        for (folder in listOf("values", "values-ar", "values-fr", "values-in", "values-ms", "values-tr", "values-ur")) {
            val words = locate("src/main/res/$folder/strings.xml").readText()
            fun line(key: String) = words.substringAfter("name=\"$key\">").substringBefore("</string>")
            assertTrue("$folder: the button is named as it is written on it", line("disclosure_preview_control").contains(line("disclosure_agree")))
        }
        // Held until their owners decide: how long messages are kept, and the way to Android's own switch.
        assertFalse(strings.contains("disclosure_preview_retention"))
        assertFalse(english("disclosure_preview_control").contains("Android"))

        val apps = locate("src/main/res/values/preview_apps.xml").readText()
        fun items(name: String) = Regex("<item>(.*?)</item>")
            .findAll(apps.substringAfter("name=\"$name\"").substringBefore("</string-array>")).map { it.groupValues[1] }.toList()
        // Mutants: a package without a name, a name without a package, YouTube Kids back in.
        assertEquals("the notice names exactly the apps the reader accepts", PreviewApps.NAME_BY_PACKAGE.values.distinct(), items("preview_app_names"))
        assertEquals("a name for every switch", MonitoredApps.APP_KEYS, PreviewApps.NAME_BY_PACKAGE.keys.map { PreviewApps.appKeyFor(it) }.toSet())
        val monitored = Regex("\"([a-z0-9]+(?:\\.[a-z0-9_]+)+)\"").findAll(
            locate("src/main/java/com/familyshield/agent/social/MonitoredApps.kt").readText(),
        ).map { it.groupValues[1] }.toSet()
        assertEquals("only this monitored app is left out", setOf("com.google.android.apps.youtube.kids"), monitored - PreviewApps.NAME_BY_PACKAGE.keys)
        assertEquals(null, PreviewApps.appKeyFor("com.google.android.apps.youtube.kids"))
    }

    @Test
    fun `the line for parents and the buttons scroll only when they would take more than a third of the screen`() {
        assertFalse(disclosureFooterScrolls(footerHeight = 220, screenHeight = 850))
        assertFalse(disclosureFooterScrolls(footerHeight = 200, screenHeight = 600))
        assertTrue(disclosureFooterScrolls(footerHeight = 201, screenHeight = 600))
        assertTrue(disclosureFooterScrolls(footerHeight = 420, screenHeight = 850))
    }

    /** A function's source, from its signature to the closing brace at the same indent. */
    private fun body(source: String, signature: String): String {
        val start = source.indexOf(signature)
        assertTrue("missing $signature", start >= 0)
        return source.substring(start, source.indexOf("\n    }\n", start))
    }

    private fun locate(path: String): File =
        listOf(File(path), File("app/$path"), File("apps/child-android/app/$path")).first { it.exists() }
}
