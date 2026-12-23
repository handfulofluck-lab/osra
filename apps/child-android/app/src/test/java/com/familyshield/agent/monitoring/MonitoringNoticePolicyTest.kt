package com.familyshield.agent.monitoring

import com.familyshield.agent.monitoring.MonitoringNoticePolicy.Ask
import com.familyshield.agent.monitoring.MonitoringNoticePolicy.Record
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** osra-security#219: when the notice counts as visible, and what a loss does. */
class MonitoringNoticePolicyTest {

    @Test
    fun `an unreadable state, a blocked app and a blocked channel all count as off`() {
        assertTrue(MonitoringNoticePolicy.canShow(true, 2))
        assertFalse(MonitoringNoticePolicy.canShow(false, 2))
        assertFalse(MonitoringNoticePolicy.canShow(true, MonitoringNoticePolicy.IMPORTANCE_NONE))
        assertFalse(MonitoringNoticePolicy.canShow(null, 2))
        assertFalse(MonitoringNoticePolicy.canShow(true, null))
    }

    @Test
    fun `one loss is told once and keeps its first time`() {
        val first = MonitoringNoticePolicy.next(Record(), canShow = false, setupComplete = true, nowMs = 100)
        assertTrue(first.changed && first.tellParentAndChild)
        val later = MonitoringNoticePolicy.next(first.record, canShow = false, setupComplete = true, nowMs = 900)
        assertFalse(later.changed || later.tellParentAndChild)
        assertEquals(100L, later.record.offSinceMs)

        val back = MonitoringNoticePolicy.next(later.record, canShow = true, setupComplete = true, nowMs = 1_000)
        assertTrue(back.changed)
        assertEquals(Record(), back.record)
        assertFalse(MonitoringNoticePolicy.next(back.record, canShow = true, setupComplete = true, nowMs = 1_100).changed)

        val second = MonitoringNoticePolicy.next(back.record, canShow = false, setupComplete = true, nowMs = 2_000)
        assertTrue("a new loss is told again", second.tellParentAndChild)
        assertEquals(2_000L, second.record.offSinceMs)
    }

    @Test
    fun `during setup nothing is told, and an open loss is told once setup is complete`() {
        val during = MonitoringNoticePolicy.next(Record(), canShow = false, setupComplete = false, nowMs = 100)
        assertFalse(during.tellParentAndChild)
        val after = MonitoringNoticePolicy.next(during.record, canShow = false, setupComplete = true, nowMs = 500)
        assertTrue(after.tellParentAndChild)
        assertEquals(100L, after.record.offSinceMs)
    }

    @Test
    fun `the button leads to the prompt, the app page or the channel page`() {
        assertEquals(Ask.SYSTEM_PROMPT, MonitoringNoticePolicy.ask(34, permissionGranted = false, appNotificationsOn = false))
        assertEquals(Ask.APP_SETTINGS, MonitoringNoticePolicy.ask(31, permissionGranted = true, appNotificationsOn = false))
        assertEquals(Ask.CHANNEL_SETTINGS, MonitoringNoticePolicy.ask(34, permissionGranted = true, appNotificationsOn = true))
        assertTrue(MonitoringNoticePolicy.openSettingsAfterPrompt(granted = false, rationaleBefore = false, rationaleAfter = false))
        assertFalse("a first No is an answer", MonitoringNoticePolicy.openSettingsAfterPrompt(false, rationaleBefore = false, rationaleAfter = true))
        assertFalse(MonitoringNoticePolicy.openSettingsAfterPrompt(true, rationaleBefore = false, rationaleAfter = false))
    }

    /** Open decision: this row changes together with the answer, never before it. */
    @Test
    fun `nothing pauses until the decision is made, and Full never pauses`() {
        assertEquals(emptySet<MonitoringPausePolicy.Check>(), MonitoringPausePolicy.PAUSED_WITHOUT_NOTICE)
        val all = MonitoringPausePolicy.Check.values().toSet()
        for (check in all) {
            assertFalse(MonitoringPausePolicy.isPaused(check, noticeVisible = false, playBuild = true))
            assertTrue("the switch works", MonitoringPausePolicy.isPaused(check, noticeVisible = false, playBuild = true, paused = all))
            assertFalse(MonitoringPausePolicy.isPaused(check, noticeVisible = true, playBuild = true, paused = all))
            assertFalse(MonitoringPausePolicy.isPaused(check, noticeVisible = false, playBuild = false, paused = all))
        }
    }
}
