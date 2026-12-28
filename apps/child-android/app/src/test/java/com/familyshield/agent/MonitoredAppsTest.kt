package com.familyshield.agent

import com.familyshield.agent.social.MonitoredApps
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Pure-JVM tests for the monitored social-app package mapping (Features #2/#17). */
class MonitoredAppsTest {

    @Test
    fun `whatsapp and whatsapp business map to whatsapp`() {
        assertEquals("whatsapp", MonitoredApps.appKeyFor("com.whatsapp"))
        assertEquals("whatsapp", MonitoredApps.appKeyFor("com.whatsapp.w4b"))
    }

    @Test
    fun `gaming chat apps map to their keys`() {
        assertEquals("discord", MonitoredApps.appKeyFor("com.discord"))
        assertEquals("roblox", MonitoredApps.appKeyFor("com.roblox.client"))
    }

    @Test
    fun `social apps map to their keys`() {
        assertEquals("instagram", MonitoredApps.appKeyFor("com.instagram.android"))
        assertEquals("tiktok", MonitoredApps.appKeyFor("com.zhiliaoapp.musically"))
        assertEquals("tiktok", MonitoredApps.appKeyFor("com.ss.android.ugc.trill"))
        assertEquals("snapchat", MonitoredApps.appKeyFor("com.snapchat.android"))
        assertEquals("twitter", MonitoredApps.appKeyFor("com.twitter.android"))
        assertEquals("line", MonitoredApps.appKeyFor("jp.naver.line.android"))
        assertEquals("youtube", MonitoredApps.appKeyFor("com.google.android.youtube"))
        assertEquals("youtube", MonitoredApps.appKeyFor("com.google.android.apps.youtube.kids"))
        assertEquals("telegram", MonitoredApps.appKeyFor("org.telegram.messenger"))
        assertEquals("reddit", MonitoredApps.appKeyFor("com.reddit.frontpage"))
        assertEquals("messenger", MonitoredApps.appKeyFor("com.facebook.orca"))
        // #1358: Facebook is the 13th monitored app; #1470 adds Facebook Lite as its own 14th key.
        assertEquals("facebook", MonitoredApps.appKeyFor("com.facebook.katana"))
        assertEquals("facebook_lite", MonitoredApps.appKeyFor("com.facebook.lite"))
    }

    @Test
    fun `the monitored set is fourteen apps and includes facebook and facebook lite`() {
        assertEquals(14, MonitoredApps.APP_KEYS.size)
        assertEquals(true, MonitoredApps.APP_KEYS.contains("facebook"))
        assertEquals(true, MonitoredApps.APP_KEYS.contains("facebook_lite"))
    }

    @Test
    fun `unmonitored packages return null`() {
        assertNull(MonitoredApps.appKeyFor("com.android.settings"))
        assertNull(MonitoredApps.appKeyFor("com.familyshield.agent"))
        assertNull(MonitoredApps.appKeyFor("com.whatsapp2")) // not a prefix match
    }

    @Test
    fun `SMS context scope maps to the sms rule without changing the 14 app registry`() {
        assertEquals("sms", MonitoredApps.appKeyFor("sms"))
        assertEquals(14, MonitoredApps.APP_KEYS.size)
    }
}
