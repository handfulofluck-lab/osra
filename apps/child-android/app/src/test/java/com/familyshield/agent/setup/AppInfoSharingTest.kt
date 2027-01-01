package com.familyshield.agent.setup

import java.io.File
import com.familyshield.agent.telemetry.UsageStatsDelta
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #442: the list of installed apps and the screen time leave the phone only after Agree.
 *
 * Mutants:
 * - `fromName` answers AGREED for an unknown value -> [no answer is not a yes] fails.
 * - `withAppInfoChoice` returns the rows unchanged -> the rows about setup fail.
 * - Turn `SETUP_NEEDS_AGREEMENT` off -> [after Not now setup cannot finish...] fails.
 * - Drop the `appInfoShared()` check from one sender, or move it after its request -> [every sender...] fails.
 * - Drop `dropUsageBefore` from the switched-off path, or one of its lines -> [nothing counted before Agree...] fails.
 * - Send `minutes` without the baseline -> [the live view leaves out...] and [every sender...] fail.
 * - Keep the switch when the phone is unpaired -> [the answer goes with the pairing] fails.
 *
 * `UsageReporter` needs Android and Room, so its order is read from the source, as in `UsageReporterConsentWiringTest`.
 */
class AppInfoSharingTest {
    private val usage = source("telemetry/UsageReporter.kt")
    private val pairing = source("setup/PairingActivity.kt")

    @Test
    fun `no answer is not a yes`() {
        assertEquals(AppInfoSharing.Choice.UNDECIDED, AppInfoSharing.fromName(null))
        assertEquals(AppInfoSharing.Choice.UNDECIDED, AppInfoSharing.fromName("yes"))
        assertEquals(AppInfoSharing.Choice.AGREED, AppInfoSharing.fromName("AGREED"))
        assertEquals(AppInfoSharing.Choice.DECLINED, AppInfoSharing.fromName("DECLINED"))
    }

    @Test
    fun `a phone that already has usage access is still asked`() {
        val rows = OnboardingPolicy.withAppInfoChoice(all(), AppInfoSharing.Choice.UNDECIDED)
        assertEquals(listOf(OnboardingPolicy.Grant.USAGE_ACCESS), OnboardingPolicy.missingRequired(rows))
    }

    @Test
    fun `after Not now setup cannot finish and the row stays to ask again`() {
        val rows = OnboardingPolicy.withAppInfoChoice(all(), AppInfoSharing.Choice.DECLINED)
        assertFalse(OnboardingPolicy.canComplete(rows))
        assertEquals(listOf(OnboardingPolicy.Grant.USAGE_ACCESS), OnboardingPolicy.missingRequired(rows))
        AppInfoSharing.Choice.values().forEach { assertFalse(it.name, AppInfoSharing.setupMayFinishWithout(it)) }
    }

    @Test
    fun `after Agree usage access is still required`() {
        assertEquals(all(), OnboardingPolicy.withAppInfoChoice(all(), AppInfoSharing.Choice.AGREED))
        val without = OnboardingPolicy.rows { it != OnboardingPolicy.Grant.USAGE_ACCESS }
        assertFalse(OnboardingPolicy.canComplete(OnboardingPolicy.withAppInfoChoice(without, AppInfoSharing.Choice.AGREED)))
    }

    @Test
    fun `the live view leaves out the minutes from before Agree`() {
        assertEquals(5, AppInfoSharing.minutesToSend(45, today = "2026-12-24", baselineDay = "2026-12-24", baselineMinutes = 40))
        assertEquals(0, AppInfoSharing.minutesToSend(3, today = "2026-12-24", baselineDay = "2026-12-24", baselineMinutes = 40))
        assertEquals(45, AppInfoSharing.minutesToSend(45, today = "2026-12-25", baselineDay = "2026-12-24", baselineMinutes = 40))
        assertEquals(45, AppInfoSharing.minutesToSend(45, today = "2026-12-25", baselineDay = null, baselineMinutes = 0))
    }

    @Test
    fun `every sender asks the switch before its request`() {
        inOrder(body(source("apps/InstalledAppsReporter.kt"), "suspend fun reportIfChanged("), GATE, "seedFirstUseOnce()", "api.postInstalledApps(")
        inOrder(body(source("receivers/InstallAlertDelivery.kt"), "    suspend fun deliver("), GATE, "api.postInternalAlert(")
        inOrder(body(usage, "private suspend fun reportFirstUseIfNeeded("), GATE, "api.postInternalAlert(")
        inOrder(body(usage, "suspend fun postLiveActivity("), GATE, "AppInfoSharing.liveMinutes(", "api.postActivityEvents(")
        inOrder(body(usage, "suspend fun aggregateAndUpload("), GATE, "postCheckInWithoutUsage(deviceId)", "return@withLock", "api.postTelemetry(")
        val checkIn = body(usage, "private suspend fun postCheckInWithoutUsage(")
        for (empty in listOf("appUsage = emptyList()", "totalMinutes = 0", "unlockCount = 0", "appInfoShared = false")) {
            assertTrue(empty, checkIn.contains(empty))
        }
    }

    @Test
    fun `nothing counted before Agree is sent later`() {
        val upload = body(usage, "suspend fun aggregateAndUpload(")
        inOrder(upload, GATE, "dropUsageBefore(System.currentTimeMillis())", "< agreedAt) dropUsageBefore(agreedAt)", "val watermark =")
        val drop = body(usage, "private suspend fun dropUsageBefore(")
        for (carry in listOf("KEY_WATERMARK, startMs", "deleteOlderThan(startMs)", "unlockCounter.set(0)", "setUsageStatsSnapshot(", "setUsageRemainderMs(emptyMap(), null)", "setPendingUsageBatchJson(null)")) {
            assertTrue(carry, drop.contains(carry))
        }
    }

    /**
     * Kimi-Mac on #2142: usage counted since the last check-in, and Android answers nothing at Agree. Mutant: keep the
     * old snapshot (`usageStatsTotals()?.let { ... }`) -> the wiring row fails, and the third line shows what would leave.
     */
    @Test
    fun `an empty usage query at Agree cannot send minutes from before it`() {
        val drop = body(usage, "private suspend fun dropUsageBefore(")
        inOrder(drop, "val totals = usageStatsTotals()", "if (totals == null) settings.clearUsageStatsSnapshot()")
        assertEquals("first upload after Agree", 0, UsageStatsDelta.deltaForUpload(40, null, rollover = false, hasSnapshot = false))
        assertEquals("with the old snapshot", 15, UsageStatsDelta.deltaForUpload(40, 25, rollover = false, hasSnapshot = true))
        assertTrue(
            body(source("data/AgentSettings.kt"), "suspend fun clearUsageStatsSnapshot(").contains("it.remove(KEY_USAGE_STATS_SNAPSHOT)"),
        )
    }

    @Test
    fun `only the disclosure's Agree switches it on, and Not now switches it off`() {
        val main = locate("src/main").walkTopDown().filter { it.extension == "kt" }.toList()
        assertEquals(listOf("PairingActivity.kt"), main.filter { it.readText().contains("AppInfoSharing.agree(") }.map { it.name })
        assertTrue(body(pairing, "private fun openAfterAgreement(").contains("AppInfoSharing.agree("))
        assertTrue(pairing.contains("if (asked == DisclosureTopic.APP_INFO) declineAppInfo()"))
    }

    @Test
    fun `a paired phone is asked only behind the parent PIN`() {
        inOrder(body(pairing, "private fun askAppInfoAfterPin("), "Choice.UNDECIDED", "requestDisclosure(DisclosureTopic.APP_INFO)")
        assertEquals(1, Regex("(?<!fun )askAppInfoAfterPin\\(\\)").findAll(pairing).count())
        inOrder(pairing, "onFinishSetup = {", "requirePin(TamperGuardActivity.REASON_PARENT_SETTINGS) {", "askAppInfoAfterPin()", "onInstallUpdate = {")
    }

    @Test
    fun `the answer goes with the pairing`() {
        assertTrue(body(source("data/AgentSettings.kt"), "suspend fun clearPairing(").contains("AppInfoSharing.clear(context)"))
    }

    /** What it does is in `RemovedAndPairedAgainTest`. Mutants: take over after the credentials; mark every answer as given in setup. */
    @Test
    fun `an answer is taken over before the new credentials, and marked only on a phone without a pairing`() {
        inOrder(
            body(source("data/AgentSettings.kt"), "suspend fun savePairing("),
            "!com.familyshield.agent.setup.AppInfoSharing.takeOverForPairing(context)) {",
            "return@withLock false",
            "if (!secureWriter.writePairing(",
            "AppInfoSharing.pairingNotStored(context)",
            "return@withLock false",
        )
        assertEquals(2, pairing.split("beforePairing = noPairing)").size - 1)
        assertTrue(pairing.contains("hasNoPairing(): Boolean = PairingClassifier.canStartSave(settings.currentDecisionSnapshot())"))
    }

    /**
     * Antigravity on #2315. Mutants: read the pairing only when the answer comes back; read it twice there (a removal in
     * between would mark the answer for the next family); forget it when Android rebuilds the page.
     */
    @Test
    fun `an answer to a question opened on a paired phone is thrown away when that pairing is gone`() {
        assertFalse(AppInfoSharing.answerCounts(openedWithoutPairing = false, noPairingNow = true))
        assertTrue("setup", AppInfoSharing.answerCounts(openedWithoutPairing = true, noPairingNow = true))
        assertTrue("still paired", AppInfoSharing.answerCounts(openedWithoutPairing = false, noPairingNow = false))
        assertTrue("restart in setup", AppInfoSharing.answerCounts(openedWithoutPairing = true, noPairingNow = false))

        inOrder(pairing, "disclosureOpenedWithoutPairing = hasNoPairing()", "disclosureLauncher.launch(topic)")
        val check = "AppInfoSharing.answerCounts(disclosureOpenedWithoutPairing, noPairing)"
        for ((function, write) in listOf("declineAppInfo(" to "AppInfoSharing.decline(", "openAfterAgreement(" to "AppInfoSharing.agree(")) {
            val body = body(pairing, "private fun $function")
            inOrder(body, "val noPairing = hasNoPairing()", check, "return", write)
            assertEquals(function, 1, body.split("hasNoPairing()").size - 1)
        }
        assertTrue(pairing.contains("outState.putBoolean(KEY_DISCLOSURE_WITHOUT_PAIRING, disclosureOpenedWithoutPairing)"))
        assertTrue(pairing.contains("savedInstanceState?.getBoolean(KEY_DISCLOSURE_WITHOUT_PAIRING, false)"))
    }

    @Test
    fun `the privacy policy is on every disclosure and in parent settings`() {
        assertEquals("https://osratech.com/privacy/", PrivacyPolicyLink.URL)
        assertTrue(source("setup/DisclosureActivity.kt").contains("onPrivacyPolicy = { PrivacyPolicyLink.open(this) }"))
        assertTrue(source("ui/disclosure/DisclosureScreen.kt").contains("onClick = onPrivacyPolicy"))
        assertTrue(body(pairing, "private fun showParentSettings(").contains("PrivacyPolicyLink.open("))
    }

    private fun all() = OnboardingPolicy.rows { true }

    private fun inOrder(text: String, vararg parts: String) {
        var from = 0
        for (part in parts) {
            val at = text.indexOf(part, from)
            assertTrue("missing or out of order: $part", at >= 0)
            from = at + part.length
        }
    }

    private fun body(source: String, signature: String): String {
        val start = source.indexOf(signature)
        assertTrue("missing $signature", start >= 0)
        return source.substring(start, source.indexOf("\n    }\n", start))
    }

    private fun source(path: String) = File(locate("src/main/java/com/familyshield/agent"), path).readText().replace("\r\n", "\n")

    private fun locate(path: String): File =
        listOf(File(path), File("app/$path"), File("apps/child-android/app/$path")).first { it.exists() }

    private companion object {
        const val GATE = "if (!settings.appInfoShared())"
    }
}
