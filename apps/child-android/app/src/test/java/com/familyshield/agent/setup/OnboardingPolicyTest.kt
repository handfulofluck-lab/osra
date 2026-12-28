package com.familyshield.agent.setup

import com.familyshield.agent.R
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.network.dto.SchoolHoursDto
import com.familyshield.agent.network.dto.ScreenTimeRuleDto
import com.familyshield.agent.network.dto.WebFilterRuleDto
import com.familyshield.agent.setup.OnboardingPolicy.Grant
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Plan 1.6: the checklist rules — pairing is complete only when every required grant is in. */
class OnboardingPolicyTest {

    @Test
    fun `required set is the nine Full grants (eight on Play where notification listener is absent)`() {
        val required = Grant.values().filter { it.required }
        assertEquals(
            listOf(
                Grant.ACCESSIBILITY,
                Grant.USAGE_ACCESS,
                Grant.OVERLAY,
                Grant.BATTERY,
                Grant.DEVICE_ADMIN,
                Grant.WEB_FILTER,
                Grant.LOCATION,
                Grant.NOTIFICATIONS,
                Grant.PRIVATE_DNS,
                Grant.NOTIFICATION_LISTENER,
            ),
            required,
        )
        assertTrue(Grant.NOTIFICATION_LISTENER.required)
    }

    @Test
    fun `cannot complete while a required grant is missing, can with only recommended ones missing`() {
        val allRequired = OnboardingPolicy.rows { it != Grant.USB_DEBUGGING }
        assertTrue(OnboardingPolicy.canComplete(allRequired))
        assertEquals("All done. Your phone is protected.", OnboardingPolicy.progressLine(allRequired))

        val noNotificationOnFull = OnboardingPolicy.rows(notificationCaptureAvailable = true) { it != Grant.NOTIFICATION_LISTENER }
        assertFalse(OnboardingPolicy.canComplete(noNotificationOnFull))
        assertEquals(listOf(Grant.NOTIFICATION_LISTENER), OnboardingPolicy.missingRequired(noNotificationOnFull))

        val noOverlay = OnboardingPolicy.rows { it != Grant.OVERLAY }
        assertFalse(OnboardingPolicy.canComplete(noOverlay))
        assertEquals(listOf(Grant.OVERLAY), OnboardingPolicy.missingRequired(noOverlay))
        assertEquals("8 of 9 steps done", OnboardingPolicy.progressLine(noOverlay))

        val nothing = OnboardingPolicy.rows { false }
        assertEquals(9, OnboardingPolicy.missingRequired(nothing).size)
    }

    @Test
    fun `the battery setting is required whoever made the phone, in both builds`() {
        for (maker in listOf("samsung", "Google", "HUAWEI", "motorola", "Xiaomi", "Redmi", null)) {
            for (full in listOf(true, false)) {
                val rows = OnboardingPolicy.rows(full, maker) { it != Grant.BATTERY && it != Grant.USB_DEBUGGING }
                assertEquals("$maker full=$full", listOf(Grant.BATTERY), OnboardingPolicy.missingRequired(rows))
                assertFalse(OnboardingPolicy.canComplete(rows))
            }
        }
    }

    @Test
    fun `a phone without the battery switch isn't asked for it and can finish`() {
        val rows = OnboardingPolicy.rows(batterySwitchAvailable = false) { it != Grant.USB_DEBUGGING }
        assertFalse(rows.any { it.grant == Grant.BATTERY })
        assertTrue(OnboardingPolicy.canComplete(rows))
    }

    @Test
    fun `battery comes before device admin, which greys the setting out`() {
        val order = OnboardingPolicy.rows { false }.map { it.grant }
        assertTrue(order.indexOf(Grant.BATTERY) < order.indexOf(Grant.DEVICE_ADMIN))
    }

    @Test
    fun `rows keep the grant order so the parent does the cheapest and most important first`() {
        val rows = OnboardingPolicy.rows { true }
        assertEquals(Grant.values().filterNot { it == Grant.INSTALL_UPDATES }, rows.map { it.grant })
        // Requiring the updater grant or leaking it into base onboarding would change setup completion.
        val fullUpdateRow = OnboardingPolicy.Row(Grant.INSTALL_UPDATES, granted = false)
        assertFalse(fullUpdateRow.required)
        assertTrue(OnboardingPolicy.canComplete(rows + fullUpdateRow))
    }

    @Test
    fun `oem hints exist where the OEM hides a switch, not elsewhere`() {
        assertNotNull(OnboardingPolicy.oemHint(Grant.BATTERY, "samsung"))
        assertNotNull(OnboardingPolicy.oemHint(Grant.ACCESSIBILITY, "Samsung"))
        assertNotNull(OnboardingPolicy.oemHint(Grant.BATTERY, "Xiaomi"))
        assertNotNull(OnboardingPolicy.oemHint(Grant.OVERLAY, "xiaomi"))
        assertNotNull(OnboardingPolicy.oemHint(Grant.BATTERY, "HUAWEI"))
        assertNull(OnboardingPolicy.oemHint(Grant.OVERLAY, "samsung"))
        assertNull(OnboardingPolicy.oemHint(Grant.BATTERY, "Google"))
        assertNull(OnboardingPolicy.oemHint(Grant.BATTERY, null))
        // #1568 / #1148: every OEM hint family resolves to a localized 7-language resource.
        assertEquals(R.string.oem_hint_xiaomi_overlay, OnboardingPolicy.oemHintRes(Grant.OVERLAY, "Redmi"))
        assertEquals(R.string.oem_hint_xiaomi_battery, OnboardingPolicy.oemHintRes(Grant.BATTERY, "xiaomi"))
        assertEquals(R.string.oem_hint_xiaomi_accessibility, OnboardingPolicy.oemHintRes(Grant.ACCESSIBILITY, "POCO"))
        assertEquals(R.string.oem_hint_samsung_battery, OnboardingPolicy.oemHintRes(Grant.BATTERY, "samsung"))
        assertEquals(R.string.oem_hint_samsung_accessibility, OnboardingPolicy.oemHintRes(Grant.ACCESSIBILITY, "Samsung"))
        assertEquals(R.string.oem_hint_huawei_battery, OnboardingPolicy.oemHintRes(Grant.BATTERY, "HUAWEI"))
        assertEquals(R.string.oem_hint_coloros_battery, OnboardingPolicy.oemHintRes(Grant.BATTERY, "OnePlus"))
        assertNull(OnboardingPolicy.oemHintRes(Grant.OVERLAY, "samsung"))
        assertNull(OnboardingPolicy.oemHintRes(Grant.BATTERY, "Google"))
        assertNull(OnboardingPolicy.oemHintRes(Grant.USAGE_ACCESS, "xiaomi"))
    }

    @Test
    fun `private dns is fine unless a provider hostname is set`() {
        assertTrue(OnboardingPolicy.privateDnsOk(null))
        assertTrue(OnboardingPolicy.privateDnsOk("off"))
        assertTrue(OnboardingPolicy.privateDnsOk("opportunistic"))
        assertFalse(OnboardingPolicy.privateDnsOk("hostname"))
        assertFalse(OnboardingPolicy.privateDnsOk(" HOSTNAME "))
    }

    /**
     * ADR-0016 §4: the Play artefact has no NotificationListenerService, so it must not ask for a
     * permission it cannot use — a store reviewer sees the request even when the code no-ops.
     */
    @Test
    fun `the notification row exists only in a build that can capture notifications`() {
        val full = OnboardingPolicy.rows(notificationCaptureAvailable = true) { false }
        val play = OnboardingPolicy.rows(notificationCaptureAvailable = false) { false }
        assertTrue(full.any { it.grant == OnboardingPolicy.Grant.NOTIFICATION_LISTENER })
        assertFalse(play.any { it.grant == OnboardingPolicy.Grant.NOTIFICATION_LISTENER })
        // Full requires notification access (9 grants); Play omits it and stays at 8 required grants.
        assertEquals("0 of 9 steps done", OnboardingPolicy.progressLine(full))
        assertEquals("0 of 8 steps done", OnboardingPolicy.progressLine(play))
        val playAllGranted = OnboardingPolicy.rows(notificationCaptureAvailable = false) { true }
        assertTrue(OnboardingPolicy.canComplete(playAllGranted))
        assertTrue(OnboardingPolicy.canComplete(OnboardingPolicy.rows(notificationCaptureAvailable = true) { true }))
    }

    /** ADR-0021 B3: a build that cannot capture something says so, next to the grants. */
    @Test
    fun `the capture notice appears whenever this build misses a capture path`() {
        assertNull(OnboardingPolicy.captureNotice(notificationCaptureAvailable = true, callSmsCaptureAvailable = true))
        assertNull(OnboardingPolicy.captureNoticeRes(notificationCaptureAvailable = true, callSmsCaptureAvailable = true))
        for ((notifications, callSms) in listOf(false to false, false to true, true to false)) {
            assertEquals(
                "This version captures messages from the screen only.",
                OnboardingPolicy.captureNotice(notifications, callSms),
            )
            assertEquals(R.string.onboarding_capture_screen_only, OnboardingPolicy.captureNoticeRes(notifications, callSms))
        }
    }

    @Test
    fun `#81 - USB debugging off is recommended, not required, and listed after the required steps`() {
        assertFalse(Grant.USB_DEBUGGING.required)
        val order = OnboardingPolicy.rows { true }.map { it.grant }
        assertEquals(order.indexOf(Grant.PRIVATE_DNS) + 1, order.indexOf(Grant.USB_DEBUGGING))
        assertTrue("a missing USB row never blocks completion", OnboardingPolicy.canComplete(OnboardingPolicy.rows { it != Grant.USB_DEBUGGING }))
    }

    @Test
    fun `#81 - ADB_ENABLED 1 means USB debugging is on, 0 or unreadable means off`() {
        assertFalse(OnboardingPolicy.usbDebuggingOff(1))
        assertTrue(OnboardingPolicy.usbDebuggingOff(0))
        assertTrue(OnboardingPolicy.usbDebuggingOff(null))
    }

    @Test
    fun `#1208 - formatWesternInt emits Western ASCII digits even under Arabic-Indic default locale`() {
        val prev = Locale.getDefault()
        try {
            Locale.setDefault(Locale.forLanguageTag("ar-AE-u-nu-arab"))
            val formatted = OnboardingPolicy.formatWesternInt(8)
            assertEquals("8", formatted)
            val arLine = String.format(
                Locale.getDefault(),
                "الخطوات المكتملة: %1\$s من %2\$s",
                OnboardingPolicy.formatWesternInt(0),
                OnboardingPolicy.formatWesternInt(8),
            )
            assertEquals("الخطوات المكتملة: 0 من 8", arLine)
            assertFalse(
                "No Arabic-Indic digits may appear in progress line: $arLine",
                arLine.any { it in '\u0660'..'\u0669' || it in '\u06F0'..'\u06F9' },
            )
        } finally {
            Locale.setDefault(prev)
        }
    }

    @Test
    fun `#1208 B2 - agreementRulesSummary hides when null or empty and lists real family rules when present`() {
        assertNull(OnboardingPolicy.agreementRulesSummary(null))
        assertNull(
            OnboardingPolicy.agreementRulesSummary(
                RuleSetDto(
                    screenTime = ScreenTimeRuleDto(
                        dailyLimitMinutes = 0,
                        bedtimeStart = "",
                        bedtimeEnd = "",
                        schoolHours = SchoolHoursDto(days = emptyList()),
                    ),
                    webFilter = WebFilterRuleDto(blockedCategories = emptyList()),
                ),
            ),
        )

        val populated = OnboardingPolicy.agreementRulesSummary(
            RuleSetDto(
                screenTime = ScreenTimeRuleDto(
                    dailyLimitMinutes = 120,
                    bedtimeStart = "21:00",
                    bedtimeEnd = "07:00",
                    schoolHours = SchoolHoursDto(start = "08:00", end = "14:30", days = listOf(1, 2, 3, 4, 5)),
                ),
                webFilter = WebFilterRuleDto(blockedCategories = listOf("pornography", "gambling", "pornography")),
            ),
        )
        assertNotNull(populated)
        assertEquals(120, populated!!.dailyLimitMinutes)
        assertEquals("21:00", populated.bedtimeStart)
        assertEquals("07:00", populated.bedtimeEnd)
        assertEquals("08:00", populated.schoolStart)
        assertEquals("14:30", populated.schoolEnd)
        assertEquals(listOf("pornography", "gambling"), populated.blockedCategories)
        assertNotNull(OnboardingPolicy.webCategoryLabelRes("pornography"))
        assertNotNull(OnboardingPolicy.webCategoryLabelRes("gambling"))
        assertNull(OnboardingPolicy.webCategoryLabelRes("unknown_category"))
    }
}
