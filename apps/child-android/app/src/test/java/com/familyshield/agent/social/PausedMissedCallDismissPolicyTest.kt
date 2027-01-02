package com.familyshield.agent.social

import com.familyshield.agent.enforcement.EssentialPackages
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.social.PausedMissedCallDismissPolicy.Notice
import com.familyshield.agent.social.PausedMissedCallDismissPolicy.RecordOutcome
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Part of #1052 (Option 1): pure JVM boundary tests for [PausedMissedCallDismissPolicy].
 * Runs on both Play and Full suites so every exclusion, positive chat-app check, and record-first
 * rule stays pinned.
 */
class PausedMissedCallDismissPolicyTest {

    private class FakeFacts(
        private val systemPkgs: Set<String> = emptySet(),
        private val dialers: Set<String> = emptySet(),
        private val homes: Set<String> = emptySet(),
    ) : PackageFacts {
        override fun isSystemApp(pkg: String): Boolean = pkg in systemPkgs
        override fun dialerRoleHolders(): Set<String> = dialers
        override fun homePackages(): Set<String> = homes
    }

    private fun notice(
        pkg: String = "com.whatsapp",
        key: String = "0|$pkg|42|null|10123",
        category: String? = PausedMissedCallDismissPolicy.CATEGORY_MISSED_CALL,
        isGroupSummary: Boolean = false,
        isClearable: Boolean = true,
        isOngoing: Boolean = false,
    ) = Notice(
        packageId = pkg,
        key = key,
        category = category,
        isGroupSummary = isGroupSummary,
        isClearable = isClearable,
        isOngoing = isOngoing,
    )

    // Mutant: invert internetPaused or allow dismissal when internet is not paused or consent is paused.
    @Test
    fun `dismisses monitored chat missed call only while internet is paused, consent active, and record written`() {
        val facts = FakeFacts()
        assertTrue(
            PausedMissedCallDismissPolicy.shouldDismiss(
                notice = notice(pkg = "com.whatsapp"),
                internetPaused = true,
                consentPaused = false,
                recordOutcome = RecordOutcome.WRITTEN,
                alwaysAllowedApps = emptySet(),
                packageFacts = facts,
            ),
        )
        assertTrue(
            PausedMissedCallDismissPolicy.shouldDismiss(
                notice = notice(pkg = "com.whatsapp.w4b"),
                internetPaused = true,
                consentPaused = false,
                recordOutcome = RecordOutcome.WRITTEN,
                alwaysAllowedApps = emptySet(),
                packageFacts = facts,
            ),
        )
        assertFalse(
            "must never dismiss when internet is not paused",
            PausedMissedCallDismissPolicy.shouldDismiss(
                notice = notice(),
                internetPaused = false,
                consentPaused = false,
                recordOutcome = RecordOutcome.WRITTEN,
                alwaysAllowedApps = emptySet(),
                packageFacts = facts,
            ),
        )
        assertFalse(
            "must never dismiss when consent is paused",
            PausedMissedCallDismissPolicy.shouldDismiss(
                notice = notice(),
                internetPaused = true,
                consentPaused = true,
                recordOutcome = RecordOutcome.WRITTEN,
                alwaysAllowedApps = emptySet(),
                packageFacts = facts,
            ),
        )
    }

    // Mutant: accept RecordOutcome.FAILED or RecordOutcome.NOT_TRACKED instead of requiring WRITTEN.
    @Test
    fun `keeps notice when writing the parent record failed or no parent record was written`() {
        val facts = FakeFacts()
        assertFalse(
            "FAILED must keep the notice",
            PausedMissedCallDismissPolicy.shouldDismiss(
                notice = notice(pkg = "com.whatsapp"),
                internetPaused = true,
                consentPaused = false,
                recordOutcome = RecordOutcome.FAILED,
                alwaysAllowedApps = emptySet(),
                packageFacts = facts,
            ),
        )
        assertFalse(
            "NOT_TRACKED on WhatsApp (e.g. call list off) must keep the notice",
            PausedMissedCallDismissPolicy.shouldDismiss(
                notice = notice(pkg = "com.whatsapp"),
                internetPaused = true,
                consentPaused = false,
                recordOutcome = RecordOutcome.NOT_TRACKED,
                alwaysAllowedApps = emptySet(),
                packageFacts = facts,
            ),
        )
        assertFalse(
            "NOT_TRACKED on another monitored chat app with no parent record must keep the notice",
            PausedMissedCallDismissPolicy.shouldDismiss(
                notice = notice(pkg = "org.telegram.messenger"),
                internetPaused = true,
                consentPaused = false,
                recordOutcome = RecordOutcome.NOT_TRACKED,
                alwaysAllowedApps = emptySet(),
                packageFacts = facts,
            ),
        )
    }

    // Mutant: drop positive MonitoredApps allow-list or accept internal "sms" key / unknown caller-ID packages.
    @Test
    fun `keeps missed-call notices from unknown apps, third-party caller-ID apps, and internal sms key`() {
        val facts = FakeFacts()
        val nonChatPackages = listOf(
            "com.truecaller",
            "com.example.callerid",
            "com.unrelated.utility",
            "sms",
        )
        for (pkg in nonChatPackages) {
            assertFalse(
                "non-monitored package $pkg must stay even with WRITTEN",
                PausedMissedCallDismissPolicy.shouldDismiss(
                    notice = notice(pkg = pkg),
                    internetPaused = true,
                    consentPaused = false,
                    recordOutcome = RecordOutcome.WRITTEN,
                    alwaysAllowedApps = emptySet(),
                    packageFacts = facts,
                ),
            )
        }
    }

    // Mutant: accept CATEGORY_CALL, CATEGORY_MESSAGE, or null, or ignore FLAG_GROUP_SUMMARY / isClearable / isOngoing.
    @Test
    fun `dismisses only clearable non-ongoing non-summary CATEGORY_MISSED_CALL notices`() {
        val facts = FakeFacts()
        for (cat in listOf("call", "msg", "status", "social", "", null)) {
            assertFalse(
                "category=$cat must not be dismissed",
                PausedMissedCallDismissPolicy.shouldDismiss(
                    notice = notice(category = cat),
                    internetPaused = true,
                    consentPaused = false,
                    recordOutcome = RecordOutcome.WRITTEN,
                    alwaysAllowedApps = emptySet(),
                    packageFacts = facts,
                ),
            )
        }
        assertFalse(
            "group summary must stay intact when a child notice is dismissed",
            PausedMissedCallDismissPolicy.shouldDismiss(
                notice = notice(isGroupSummary = true),
                internetPaused = true,
                consentPaused = false,
                recordOutcome = RecordOutcome.WRITTEN,
                alwaysAllowedApps = emptySet(),
                packageFacts = facts,
            ),
        )
        assertFalse(
            "non-clearable notice must stay",
            PausedMissedCallDismissPolicy.shouldDismiss(
                notice = notice(isClearable = false),
                internetPaused = true,
                consentPaused = false,
                recordOutcome = RecordOutcome.WRITTEN,
                alwaysAllowedApps = emptySet(),
                packageFacts = facts,
            ),
        )
        assertFalse(
            "ongoing notice must stay",
            PausedMissedCallDismissPolicy.shouldDismiss(
                notice = notice(isOngoing = true),
                internetPaused = true,
                consentPaused = false,
                recordOutcome = RecordOutcome.WRITTEN,
                alwaysAllowedApps = emptySet(),
                packageFacts = facts,
            ),
        )
        assertFalse(
            "blank key must not be dismissed",
            PausedMissedCallDismissPolicy.shouldDismiss(
                notice = notice(key = "  "),
                internetPaused = true,
                consentPaused = false,
                recordOutcome = RecordOutcome.WRITTEN,
                alwaysAllowedApps = emptySet(),
                packageFacts = facts,
            ),
        )
    }

    // Mutant: skip alwaysAllowedApps check, skip EssentialPackages / dialer / emergency / OEM phone / own package check.
    @Test
    fun `never dismisses always-allowed apps, phone or dialer apps, emergency apps, or own package`() {
        val facts = FakeFacts(
            systemPkgs = setOf(
                "com.oem.custom.dialer",
                "com.oem.emergency.call",
                "com.android.server.telecom",
            ),
            dialers = setOf("com.user.installed.dialer"),
            homes = setOf("com.oem.launcher"),
        )
        assertFalse(
            "always-allowed chat app must never be dismissed",
            PausedMissedCallDismissPolicy.shouldDismiss(
                notice = notice(pkg = "com.whatsapp"),
                internetPaused = true,
                consentPaused = false,
                recordOutcome = RecordOutcome.WRITTEN,
                alwaysAllowedApps = setOf("com.whatsapp"),
                packageFacts = facts,
            ),
        )
        val neverDismissPkgs = listOf(
            "com.google.android.dialer",
            "com.samsung.android.dialer",
            "com.android.phone",
            "com.android.server.telecom",
            "com.android.emergency",
            "com.oem.custom.dialer",
            "com.oem.emergency.call",
            "com.user.installed.dialer",
            "com.oem.launcher",
            EssentialPackages.OWN_PACKAGE,
            EssentialPackages.FRAMEWORK_PACKAGE,
            "",
        )
        for (pkg in neverDismissPkgs) {
            assertFalse(
                "exempt package $pkg must never be dismissed even with WRITTEN",
                PausedMissedCallDismissPolicy.shouldDismiss(
                    notice = notice(pkg = pkg),
                    internetPaused = true,
                    consentPaused = false,
                    recordOutcome = RecordOutcome.WRITTEN,
                    alwaysAllowedApps = emptySet(),
                    packageFacts = facts,
                ),
            )
        }
    }
}
