package com.familyshield.agent.social

import android.content.Context
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

/**
 * #1721 item 1: narrow active-visit header-loss continuity across all 13 non-WhatsApp monitored
 * apps (`MonitoredApps.APP_KEYS - "whatsapp"`).
 *
 * Mutants:
 * - Removing `GenericWindowContinuity.filterOccurrences` from `SocialCapture`: the 13-app
 *   header-loss duplicate test fails (emits a second `"Unknown contact"` scan).
 * - Refreshing `anchoredAtElapsedMs` on headerless reads: the non-refreshing 5 s monotonic expiry
 *   test fails.
 * - Dropping `windowGeneration` or `allowWindowLink` checks: the straddling `TYPE_WINDOW_STATE_CHANGED`
 *   test fails (swallows a capture after a visit transition).
 * - Stamping the prior contact name onto a genuinely new line during a headerless read: the
 *   genuinely-new-line test fails (must keep `contact == null` and `contactUncertain == true`).
 */
class GenericWindowContinuity1721Test {

    private val nonWhatsAppPackages: Map<String, String> = linkedMapOf(
        "instagram" to "com.instagram.android",
        "tiktok" to "com.zhiliaoapp.musically",
        "snapchat" to "com.snapchat.android",
        "twitter" to "com.twitter.android",
        "discord" to "com.discord",
        "roblox" to "com.roblox.client",
        "line" to "jp.naver.line.android",
        "youtube" to "com.google.android.youtube",
        "telegram" to "org.telegram.messenger",
        "reddit" to "com.reddit.frontpage",
        "messenger" to "com.facebook.orca",
        "facebook" to "com.facebook.katana",
        "facebook_lite" to "com.facebook.lite",
    )

    @Test
    fun `test fixture covers every non-WhatsApp key in MonitoredApps APP_KEYS`() {
        assertEquals(MonitoredApps.APP_KEYS - "whatsapp", nonWhatsAppPackages.keys)
        for ((appKey, pkg) in nonWhatsAppPackages) {
            assertEquals(appKey, MonitoredApps.appKeyFor(pkg))
        }
    }

    @Test
    fun `brief header loss suppresses duplicate already-seen line across all 13 non-WhatsApp apps while keeping genuinely new lines unknown`() {
        var nowElapsed = 10_000L
        val continuity = GenericWindowContinuity(elapsedRealtimeMs = { nowElapsed })

        for ((appKey, pkg) in nonWhatsAppPackages) {
            val occSeen = "$appKey:screen:seen:0"
            val occNew = "$appKey:screen:brandnew:0"

            // 1. Named active-visit read emits and anchors window 42.
            val first = continuity.filterOccurrences(
                appKey = appKey,
                packageId = pkg,
                userId = 0,
                windowId = 42,
                contact = "Saved Peer",
                occurrences = listOf(occSeen to "first synthetic line"),
                windowGeneration = 1L,
                allowWindowLink = true,
            )
            assertEquals("named read for $appKey", "first synthetic line", first.single().second)
            assertTrue(first.single().first.isNotBlank())

            // 2. Brief headerless redraw 2 s later on same window & generation: already-seen line
            //    suppressed (0 duplicate "Unknown contact"), genuinely new line still passes through.
            nowElapsed += 2_000L
            val second = continuity.filterOccurrences(
                appKey = appKey,
                packageId = pkg,
                userId = 0,
                windowId = 42,
                contact = null,
                occurrences = listOf(occSeen to "first synthetic line", occNew to "brand new synthetic line"),
                windowGeneration = 1L,
                allowWindowLink = true,
            )
            assertEquals("headerless redraw for $appKey", "brand new synthetic line", second.single().second)
            assertTrue(second.single().first != occSeen)
        }
    }

    @Test
    fun `monotonic 5 s active-visit window is non-refreshing and fails closed after expiry`() {
        var nowElapsed = 100_000L
        val continuity = GenericWindowContinuity(elapsedRealtimeMs = { nowElapsed })
        val occ = "instagram:screen:line1:0"

        continuity.filterOccurrences(
            appKey = "instagram",
            packageId = "com.instagram.android",
            userId = 0,
            windowId = 7,
            contact = "Peer A",
            occurrences = listOf(occ to "synthetic line"),
            windowGeneration = 3L,
            allowWindowLink = true,
        )

        // Headerless redraw at +3 s suppresses duplicate, must NOT refresh anchor timestamp.
        nowElapsed += 3_000L
        assertTrue(
            continuity.filterOccurrences(
                appKey = "instagram",
                packageId = "com.instagram.android",
                userId = 0,
                windowId = 7,
                contact = null,
                occurrences = listOf(occ to "synthetic line"),
                windowGeneration = 3L,
                allowWindowLink = true,
            ).isEmpty(),
        )

        // Another +3 s (= +6 s since last named header, only +3 s since headerless redraw): expired -> emits.
        nowElapsed += 3_000L
        val afterExpiry = continuity.filterOccurrences(
            appKey = "instagram",
            packageId = "com.instagram.android",
            userId = 0,
            windowId = 7,
            contact = null,
            occurrences = listOf(occ to "synthetic line"),
            windowGeneration = 3L,
            allowWindowLink = true,
        )
        assertEquals("synthetic line", afterExpiry.single().second)
        assertTrue(afterExpiry.single().first.isNotBlank())
    }

    @Test
    fun `different windowId, Dual Apps userId, generation, contact switch, and invalidation stay strictly isolated`() {
        var nowElapsed = 50_000L
        val continuity = GenericWindowContinuity(elapsedRealtimeMs = { nowElapsed })
        val occPrimary = "telegram:screen:line1:0"
        val occDual = "telegram:u999:screen:line1:0"

        continuity.filterOccurrences(
            appKey = "telegram",
            packageId = "org.telegram.messenger",
            userId = 0,
            windowId = 10,
            contact = "Peer One",
            occurrences = listOf(occPrimary to "same words"),
            windowGeneration = 5L,
            allowWindowLink = true,
        )

        // Different windowId -> fails closed (emits).
        assertEquals(
            listOf("same words"),
            continuity.filterOccurrences("telegram", "org.telegram.messenger", 0, 11, null, listOf(occPrimary to "same words"), 5L, true).map { it.second },
        )
        // Different Dual Apps userId -> fails closed (emits).
        assertEquals(
            listOf("same words"),
            continuity.filterOccurrences("telegram", "org.telegram.messenger", 999, 10, null, listOf(occDual to "same words"), 5L, true).map { it.second },
        )
        // Different windowGeneration -> fails closed (emits) and drops stale link.
        assertEquals(
            listOf("same words"),
            continuity.filterOccurrences("telegram", "org.telegram.messenger", 0, 10, null, listOf(occPrimary to "same words"), 6L, true).map { it.second },
        )

        // Re-anchor then switch contact on same window -> old contact's line is forgotten.
        continuity.filterOccurrences("telegram", "org.telegram.messenger", 0, 10, "Peer One", listOf(occPrimary to "same words"), 6L, true)
        continuity.filterOccurrences("telegram", "org.telegram.messenger", 0, 10, "Peer Two", listOf("telegram:screen:other:0" to "other words"), 6L, true)
        assertEquals(
            listOf("same words"),
            continuity.filterOccurrences("telegram", "org.telegram.messenger", 0, 10, null, listOf(occPrimary to "same words"), 6L, true).map { it.second },
        )

        // forgetApp / invalidateWindowLinks / clear drop links immediately.
        continuity.filterOccurrences("telegram", "org.telegram.messenger", 0, 10, "Peer Two", listOf(occPrimary to "same words"), 6L, true)
        continuity.invalidateWindowLinks("org.telegram.messenger", userId = 0)
        assertEquals(
            listOf("same words"),
            continuity.filterOccurrences("telegram", "org.telegram.messenger", 0, 10, null, listOf(occPrimary to "same words"), 6L, true).map { it.second },
        )

        continuity.filterOccurrences("telegram", "org.telegram.messenger", 0, 10, "Peer Two", listOf(occPrimary to "same words"), 6L, true)
        continuity.forgetApp("telegram")
        assertEquals(
            listOf("same words"),
            continuity.filterOccurrences("telegram", "org.telegram.messenger", 0, 10, null, listOf(occPrimary to "same words"), 6L, true).map { it.second },
        )
    }

    @Test
    fun `end-to-end SocialCapture prevents duplicate Unknown contact on brief header drop across all 13 non-WhatsApp apps and fails closed after window state change`() {
        val rules = Mockito.mock(RuleRepository::class.java)
        for (appKey in nonWhatsAppPackages.keys) {
            Mockito.`when`(rules.socialMonitoringEnabled(appKey)).thenReturn(true)
        }
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.filesDir).thenReturn(File(System.getProperty("java.io.tmpdir")))
        val consent = Mockito.mock(ConsentState::class.java)
        Mockito.`when`(consent.isPaused()).thenReturn(false)

        fun node(text: String?, pkg: String, winId: Int, children: List<AccessibilityNodeInfo> = emptyList(), list: Boolean = false): AccessibilityNodeInfo {
            val n = Mockito.mock(AccessibilityNodeInfo::class.java)
            Mockito.`when`(n.isVisibleToUser).thenReturn(true)
            Mockito.`when`(n.isScrollable).thenReturn(list)
            Mockito.`when`(n.text).thenReturn(text)
            Mockito.`when`(n.packageName).thenReturn(pkg)
            Mockito.`when`(n.windowId).thenReturn(winId)
            Mockito.`when`(n.childCount).thenReturn(children.size)
            children.forEachIndexed { idx, child -> Mockito.`when`(n.getChild(idx)).thenReturn(child) }
            return n
        }

        fun contentEvent(pkg: String): AccessibilityEvent = Mockito.mock(AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn(pkg)
            Mockito.`when`(eventType).thenReturn(AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
        }

        fun stateEvent(pkg: String): AccessibilityEvent = Mockito.mock(AccessibilityEvent::class.java).apply {
            Mockito.`when`(packageName).thenReturn(pkg)
            Mockito.`when`(eventType).thenReturn(AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED)
        }

        for ((appKey, pkg) in nonWhatsAppPackages) {
            val queue = Mockito.mock(SocialScanQueue::class.java, org.mockito.stubbing.Answer { invocation ->
                if (invocation.method.name == "enqueueDurable") true else org.mockito.Answers.RETURNS_DEFAULTS.answer(invocation)
            })
            Mockito.`when`(queue.stagedContextSink).thenReturn(Mockito.mock(StagedChatLineSink::class.java))
            val capture = SocialCapture(rules, queue, consent, context, Mockito.mock(AgentSettings::class.java), kotlinx.coroutines.Dispatchers.Unconfined)

            val line = "this is a synthetic concerning message longer than thirty two chars for $appKey"
            val newLine = "another completely different synthetic message longer than thirty two chars for $appKey"

            // 1. Named open-chat read -> enqueues once with contact = "Peer Name".
            val namedRoot = node(null, pkg, winId = 55, children = listOf(
                node("Peer Name", pkg, winId = 55),
                node(null, pkg, winId = 55, list = true, children = listOf(node(line, pkg, winId = 55))),
            ))
            capture.onAccessibilityEvent(contentEvent(pkg), rootProvider = { namedRoot }, nowMs = 1_000L)

            // 2. Brief headerless redraw (< 5 s, same windowId, no window state change) with same line + a brand new line:
            //    already-seen line must NOT duplicate; brand new line MUST enqueue with contact = null & contactUncertain = true.
            val headerlessRoot = node(null, pkg, winId = 55, list = true, children = listOf(
                node(line, pkg, winId = 55),
                node(newLine, pkg, winId = 55),
            ))
            capture.onAccessibilityEvent(contentEvent(pkg), rootProvider = { headerlessRoot }, nowMs = 3_000L)

            val callsAfterRedraw = Mockito.mockingDetails(queue).invocations.filter { it.method.name == "enqueueDurable" }
            assertEquals("app=$appKey should enqueue exactly named + brand-new (0 duplicate)", listOf(line, newLine), callsAfterRedraw.map { it.arguments[2] })
            assertEquals("Peer Name", callsAfterRedraw[0].arguments[1])
            assertEquals(line, callsAfterRedraw[0].arguments[2])
            assertEquals("new line on headerless screen must NEVER stamp prior contact", null, callsAfterRedraw[1].arguments[1])
            assertEquals(newLine, callsAfterRedraw[1].arguments[2])
            assertEquals(true, callsAfterRedraw[1].arguments[6])
            assertEquals(Direction.UNKNOWN, callsAfterRedraw[1].arguments[9])

            // 3. TYPE_WINDOW_STATE_CHANGED invalidates the active-visit link -> subsequent headerless read emits independently.
            capture.onAccessibilityEvent(stateEvent(pkg), rootProvider = { null }, nowMs = 4_000L)
            val afterStateChange = node(null, pkg, winId = 55, children = listOf(node(line, pkg, winId = 55)))
            capture.onAccessibilityEvent(contentEvent(pkg), rootProvider = { afterStateChange }, nowMs = 6_000L)

            val callsAfterStateChange = Mockito.mockingDetails(queue).invocations.filter { it.method.name == "enqueueDurable" }
            assertEquals("app=$appKey must fail closed after window state change", 3, callsAfterStateChange.size)
            assertEquals(null, callsAfterStateChange[2].arguments[1])
            assertEquals(line, callsAfterStateChange[2].arguments[2])
        }
    }
}
