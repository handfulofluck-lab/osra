package com.familyshield.agent.social

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * #1642: Dual Messenger (Samsung user 95) / Dual Apps (Xiaomi user 999) chat capture across all 14
 * monitored apps, both sent and received, with strict per-profile isolation so user 0 "Mum" and
 * user 95 "Mum" never merge or dedupe each other.
 *
 * Mutants:
 * - Drop `userId` from `NotificationCapturePolicy.Snapshot`/`Capture` -> all-14 notification rows fail.
 * - Drop `userId` from `ConversationCapturePolicy.SeenTracker.conversationKey` -> user 0 vs 95 isolation row fails.
 * - Drop `userId` from `ConversationIdentity.hmacKey` -> verified chat key isolation row fails.
 * - Drop `userId` from `ScanDedupeTracker` / `SocialScanQueue.dedupeHash` -> cross-profile dedupe isolation row fails.
 */
class DualMessengerCapture1642Test {

    private val allFourteenPackages: Map<String, String> = linkedMapOf(
        "whatsapp" to "com.whatsapp",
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
    fun `notification capture preserves user 95 secondCopy across all 14 monitored apps without merging with user 0`() {
        assertEquals("test covers every monitored app key", MonitoredApps.APP_KEYS, allFourteenPackages.keys)
        assertEquals(14, allFourteenPackages.size)

        val tracker = NotificationCapturePolicy.BurstTracker(clock = { 10_000L })
        for ((appKey, pkg) in allFourteenPackages) {
            // Primary profile (user 0) message from "Mum"
            val primarySnap = NotificationCapturePolicy.Snapshot(
                packageId = pkg,
                key = "0|$pkg|1|null|10001",
                title = "Mum",
                text = "received in $appKey",
                postedAtMs = 1_000L,
                userId = 0,
            )
            // Clone profile (Samsung Dual Messenger user 95) message from "Mum" with identical text
            val cloneSnap = NotificationCapturePolicy.Snapshot(
                packageId = pkg,
                key = "95|$pkg|1|null|9510001",
                title = "Mum",
                text = "received in $appKey",
                postedAtMs = 1_000L,
                userId = 95,
            )

            val primaryCaptures = NotificationCapturePolicy.capturesFor(primarySnap, tracker) { _, _ -> true }
            val cloneCaptures = NotificationCapturePolicy.capturesFor(cloneSnap, tracker) { _, _ -> true }

            assertEquals("$appKey user 0 captured", 1, primaryCaptures.size)
            assertEquals("$appKey user 95 captured", 1, cloneCaptures.size)
            assertEquals(appKey, primaryCaptures[0].appKey)
            assertEquals(appKey, cloneCaptures[0].appKey)
            assertEquals(0, primaryCaptures[0].userId)
            assertFalse(primaryCaptures[0].secondCopy)
            assertEquals(95, cloneCaptures[0].userId)
            assertTrue(cloneCaptures[0].secondCopy)
            assertNotEquals(
                "$appKey occurrence ids stay distinct across profiles",
                NotificationCapturePolicy.occurrenceIdOf(primaryCaptures[0]),
                NotificationCapturePolicy.occurrenceIdOf(cloneCaptures[0]),
            )
        }
    }

    @Test
    fun `sent and received clone-profile messages stay isolated from user 0 in SeenTracker, ConversationIdentity, and ScanDedupeTracker`() {
        val seen = ConversationCapturePolicy.SeenTracker(clock = { 5_000L })
        val nodes = listOf(
            ConversationCapturePolicy.VisibleNode(
                text = "Mum",
                viewIdResourceName = "com.whatsapp:id/conversation_contact_name",
                className = "android.widget.TextView",
                isEditable = false,
                isFocused = false,
                windowId = 7,
            ),
            ConversationCapturePolicy.VisibleNode(
                text = "received line from mum",
                viewIdResourceName = "com.whatsapp:id/message_text",
                className = "android.widget.TextView",
                isEditable = false,
                isFocused = false,
                parentViewIdResourceName = "com.whatsapp:id/conversation_text_row",
                conversationRowKey = "row-in",
                windowId = 7,
                boundsLeft = 40,
                boundsRight = 460,
            ),
            ConversationCapturePolicy.VisibleNode(
                text = "10:01",
                viewIdResourceName = "com.whatsapp:id/date",
                className = "android.widget.TextView",
                isEditable = false,
                isFocused = false,
                parentViewIdResourceName = "com.whatsapp:id/conversation_text_row",
                conversationRowKey = "row-in",
                windowId = 7,
                boundsLeft = 40,
                boundsRight = 460,
            ),
            ConversationCapturePolicy.VisibleNode(
                text = "sent reply to mum",
                viewIdResourceName = "com.whatsapp:id/message_text",
                className = "android.widget.TextView",
                isEditable = false,
                isFocused = false,
                parentViewIdResourceName = "com.whatsapp:id/conversation_text_row",
                conversationRowKey = "row-out",
                windowId = 7,
                boundsLeft = 540,
                boundsRight = 960,
            ),
            ConversationCapturePolicy.VisibleNode(
                text = "10:02",
                viewIdResourceName = "com.whatsapp:id/date",
                className = "android.widget.TextView",
                isEditable = false,
                isFocused = false,
                parentViewIdResourceName = "com.whatsapp:id/conversation_text_row",
                conversationRowKey = "row-out",
                windowId = 7,
            ),
            ConversationCapturePolicy.VisibleNode(
                text = null,
                viewIdResourceName = "com.whatsapp:id/status",
                className = "android.widget.ImageView",
                isEditable = false,
                isFocused = false,
                parentViewIdResourceName = "com.whatsapp:id/conversation_text_row",
                conversationRowKey = "row-out",
                windowId = 7,
            ),
        )
        val parsed = ConversationCapturePolicy.parse(
            nodes,
            packageId = "com.whatsapp",
            containerLeft = 0,
            containerRight = 1000,
        )
        assertNotNull(parsed)
        assertEquals(listOf(Direction.INBOUND, Direction.OUTBOUND), parsed!!.directions)

        val user0Captures = seen.newCaptures("whatsapp", parsed, packageId = "com.whatsapp", userId = 0)
        val user95Captures = seen.newCaptures("whatsapp", parsed, packageId = "com.whatsapp", userId = 95)
        assertEquals("both received and sent captured in user 0", 2, user0Captures.size)
        assertEquals("both received and sent captured in user 95 without colliding with user 0", 2, user95Captures.size)
        assertEquals(listOf(Direction.INBOUND, Direction.OUTBOUND), user95Captures.map { it.direction })
        assertNotEquals(user0Captures[0].occurrenceId, user95Captures[0].occurrenceId)

        // ConversationIdentity produces distinct verified chat keys for user 0 "Mum" vs user 95 "Mum".
        val identity = ConversationIdentity(randomBytes = { ByteArray(it) { 7 } })
        val a0 = identity.assess("com.whatsapp", nodes, parsed.directions, 0L, 0L, "Mum", "gen-1", userId = 0)
        val a95 = identity.assess("com.whatsapp", nodes, parsed.directions, 0L, 0L, "Mum", "gen-1", userId = 95)
        assertNotNull(a0.verifiedChatKey)
        assertNotNull(a95.verifiedChatKey)
        assertNotEquals("user 0 and user 95 Mum chats must never share a verifiedChatKey", a0.verifiedChatKey, a95.verifiedChatKey)

        // ScanDedupeTracker isolates user 0 vs user 95 for every single monitored app (sent + received).
        val dedupe = ScanDedupeTracker()
        for (appKey in MonitoredApps.APP_KEYS) {
            for (msg in listOf("received harmful line", "sent harmful reply")) {
                assertTrue(dedupe.canEnqueue(appKey, "Mum", msg, 1_000L, ScanQueuePolicy.SOURCE_SCREEN, "occ0:$appKey:$msg", userId = 0))
                dedupe.record(appKey, "Mum", msg, 1_000L, ScanQueuePolicy.SOURCE_SCREEN, "occ0:$appKey:$msg", userId = 0)
                assertTrue(
                    "$appKey user 95 must not be deduped by user 0 receipt ($msg)",
                    dedupe.canEnqueue(appKey, "Mum", msg, 1_050L, ScanQueuePolicy.SOURCE_SCREEN, "occ95:$appKey:$msg", userId = 95),
                )
                dedupe.record(appKey, "Mum", msg, 1_050L, ScanQueuePolicy.SOURCE_SCREEN, "occ95:$appKey:$msg", userId = 95)
                assertFalse(
                    "$appKey user 95 duplicate within same profile is still deduped",
                    dedupe.canEnqueue(appKey, "Mum", msg, 1_100L, ScanQueuePolicy.SOURCE_SCREEN, "occ95:$appKey:$msg", userId = 95),
                )
                assertNotEquals(
                    SocialScanQueue.dedupeHash(appKey, "Mum", msg, userId = 0),
                    SocialScanQueue.dedupeHash(appKey, "Mum", msg, userId = 95),
                )
            }
        }
    }

    @Test
    fun `accessibility config and notification capture service preserve clone-profile visibility and userId wiring`() {
        val a11yXml = readSource("app/src/main/res/xml/accessibility_config.xml")
        assertTrue(
            "accessibility service must declare flagRetrieveInteractiveWindows so clone-profile windows reach OSRA",
            a11yXml.contains("flagRetrieveInteractiveWindows"),
        )
        assertTrue(a11yXml.contains("android:canRetrieveWindowContent=\"true\""))

        val notifSvc = readSource("app/src/full/java/com/familyshield/agent/services/NotificationCaptureService.kt")
        assertTrue("snapshotOf reads profile userId from sbn.key", notifSvc.contains("userId = userOf(sbn.key)"))
        assertTrue("capture forwards capture.userId to queue", notifSvc.contains("userId = capture.userId"))
    }

    private fun readSource(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
