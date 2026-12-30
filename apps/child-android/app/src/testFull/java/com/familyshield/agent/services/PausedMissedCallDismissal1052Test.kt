package com.familyshield.agent.services

import android.app.Application
import android.app.Notification
import android.os.Bundle
import android.os.Looper
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import androidx.room.Room
import com.familyshield.agent.comms.CallTextListPolicy
import com.familyshield.agent.comms.CommsLogger
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.data.ConsentState
import com.familyshield.agent.data.RuleRepository
import com.familyshield.agent.data.db.FamilyShieldDatabase
import com.familyshield.agent.enforcement.PackageFacts
import com.familyshield.agent.network.ApiService
import com.familyshield.agent.network.dto.RuleSetDto
import com.familyshield.agent.social.SocialScanQueue
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows
import org.robolectric.annotation.Config

/**
 * Part of #1052 (Option 1): Full-flavor integration tests with the real [NotificationCaptureService],
 * real [CommsLogger], and real in-memory Room [FamilyShieldDatabase].
 *
 * Verifies all five acceptance conditions from issue #1052:
 * 1. Parent's record is written to Room BEFORE the shade notice is dismissed; if writing fails, the notice stays.
 * 2. Only `CATEGORY_MISSED_CALL` while internet is paused; never always-allowed, phone/dialer, or emergency apps.
 * 3. Cancelling the shade notice does not touch any other notification or post-resume/active calls.
 * 4. Group summary (`FLAG_GROUP_SUMMARY`) stays intact when a single child missed-call notice is dismissed.
 * 5. No notification text is read by the dismissal path, and the new log emits only a count.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class PausedMissedCallDismissal1052Test {

    private val app: Application = RuntimeEnvironment.getApplication()
    private lateinit var db: FamilyShieldDatabase
    private lateinit var service: NotificationCaptureService
    private lateinit var comms: CommsLogger

    private var internetPaused = true
    private var consentPaused = false
    private var callListEnabled = true
    private var alwaysAllowed: List<String> = emptyList()

    private val cancelledKeys = CopyOnWriteArrayList<String>()
    private val loggedCounts = CopyOnWriteArrayList<Int>()
    private val rankingMap: NotificationListenerService.RankingMap =
        Mockito.mock(NotificationListenerService.RankingMap::class.java)

    private inline fun <reified T> mockWith(crossinline answer: (String, (Int) -> Any?) -> Any?): T =
        Mockito.mock(
            T::class.java,
            Mockito.withSettings().defaultAnswer { inv ->
                answer(inv.method.name) { inv.arguments[it] } ?: Mockito.RETURNS_DEFAULTS.answer(inv)
            },
        )

    @Before
    fun setUp() {
        db = Room.inMemoryDatabaseBuilder(app, FamilyShieldDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        val consent = mockWith<ConsentState> { name, _ ->
            when (name) {
                "isPaused" -> consentPaused
                else -> null
            }
        }
        val rules = mockWith<RuleRepository> { name, arg ->
            when (name) {
                "isInternetPaused" -> internetPaused
                "socialMonitoringEnabled" -> when (arg(0) as? String) {
                    CallTextListPolicy.KEY -> callListEnabled
                    else -> false
                }
                "cachedRules" -> RuleSetDto(alwaysAllowedApps = alwaysAllowed)
                else -> null
            }
        }
        val settings = mockWith<AgentSettings> { name, _ ->
            when (name) {
                "isSignAndUploadAllowed" -> true
                "deviceId" -> "dev-1052"
                else -> null
            }
        }
        val api = Mockito.mock(ApiService::class.java)
        val queue = Mockito.mock(SocialScanQueue::class.java)
        comms = CommsLogger(
            context = app,
            db = db,
            api = api,
            settings = settings,
            rules = rules,
            consent = consent,
            scanQueue = queue,
            usageReporter = dagger.Lazy {
                Mockito.mock(com.familyshield.agent.telemetry.UsageReporter::class.java)
            },
        )

        // Avoid `.create()`, which invokes Hilt_NotificationCaptureService.inject() against plain Robolectric Application.
        service = Robolectric.buildService(NotificationCaptureService::class.java).get()
        service.queue = queue
        service.consentState = consent
        service.comms = comms
        service.rules = rules
        service.packageFacts = object : PackageFacts {
            override fun isSystemApp(pkg: String): Boolean = pkg == "com.android.phone"
            override fun dialerRoleHolders(): Set<String> = setOf("com.google.android.dialer")
        }
        service.noticeCanceller = { key -> cancelledKeys += key }
        service.dismissCountLogger = { count -> loggedCounts += count }
    }

    @After
    fun tearDown() {
        if (db.isOpen) db.close()
    }

    private fun sbn(
        pkg: String,
        key: String,
        category: String?,
        title: String? = "Alex",
        flags: Int = 0,
        clearable: Boolean = true,
        extrasOverride: Bundle? = null,
    ): StatusBarNotification {
        val extras = extrasOverride ?: Bundle().apply {
            if (title != null) putCharSequence(Notification.EXTRA_TITLE, title)
            putCharSequence(Notification.EXTRA_TEXT, "Missed voice call")
        }
        val notification = Mockito.mock(Notification::class.java)
        notification.category = category
        notification.flags = flags
        notification.extras = extras
        val statusBar = Mockito.mock(StatusBarNotification::class.java)
        Mockito.`when`(statusBar.packageName).thenReturn(pkg)
        Mockito.`when`(statusBar.key).thenReturn(key)
        Mockito.`when`(statusBar.notification).thenReturn(notification)
        Mockito.`when`(statusBar.isClearable).thenReturn(clearable)
        Mockito.`when`(statusBar.postTime).thenReturn(1_700_000_000_000L)
        return statusBar
    }

    private fun drainMainLooper() {
        Shadows.shadowOf(Looper.getMainLooper()).idle()
    }

    private suspend fun awaitUntil(timeoutMs: Long = 3_000L, condition: suspend () -> Boolean) {
        withTimeout(timeoutMs) {
            while (!condition()) {
                drainMainLooper()
                delay(15)
            }
        }
    }

    // Mutants: dismiss before Room insert commits; skip cancelNotification after insert; log contact/package instead of count.
    @Test
    fun `writes parent missed-call record first, then dismisses WhatsApp shade notice and logs count only`() = runBlocking {
        val key = "0|com.whatsapp|101|null|10123"
        service.onNotificationPosted(sbn("com.whatsapp", key, Notification.CATEGORY_MISSED_CALL, title = "Mom"), rankingMap)

        awaitUntil { cancelledKeys.contains(key) }

        val stored = db.commsEventDao().all()
        assertEquals("parent's call record must be written before dismissal", 1, stored.size)
        assertEquals("call", stored[0].type)
        assertEquals("missed", stored[0].direction)
        assertEquals("Mom", stored[0].number)
        assertEquals(listOf(key), cancelledKeys.toList())
        assertEquals(listOf(1), loggedCounts.toList())
    }

    // Mutant: dismiss synchronously or ignore CommsLogger write failure so the notice disappears even when Room fails.
    @Test
    fun `keeps WhatsApp missed-call notice when writing the parent record fails`() = runBlocking {
        // Force the real Room `comms_events` insert to fail with SQLiteConstraintException (closing an in-memory
        // Room DB silently re-opens a fresh DB on next write, so a BEFORE INSERT trigger proves real insert failure).
        db.openHelper.writableDatabase.execSQL(
            "CREATE TRIGGER fail_comms_insert BEFORE INSERT ON comms_events " +
                "BEGIN SELECT RAISE(ABORT, 'disk full'); END",
        )

        val key = "0|com.whatsapp|102|null|10123"
        service.onNotificationPosted(sbn("com.whatsapp", key, Notification.CATEGORY_MISSED_CALL, title = "Dad"), rankingMap)

        // Allow the async coroutine + main-looper callback to run to completion.
        repeat(10) {
            drainMainLooper()
            delay(20)
        }
        assertTrue("failed insert must leave comms_events empty", db.commsEventDao().all().isEmpty())
        assertTrue("notice must stay when writing the parent record fails", cancelledKeys.isEmpty())
        assertTrue("count must not increment when nothing was dismissed", loggedCounts.isEmpty())
    }

    // Mutant: cancel FLAG_GROUP_SUMMARY alongside child notices, wiping sibling unread messages or other notices.
    @Test
    fun `keeps group summary and message notices intact when removing one missed-call child notice`() = runBlocking {
        val summaryKey = "0|com.whatsapp|1|summary|10123"
        val messageKey = "0|com.whatsapp|201|msg|10123"
        val missedKey = "0|com.whatsapp|202|missed|10123"

        service.onNotificationPosted(
            sbn(
                "com.whatsapp",
                summaryKey,
                Notification.CATEGORY_MISSED_CALL,
                title = null,
                flags = Notification.FLAG_GROUP_SUMMARY,
            ),
            rankingMap,
        )
        service.onNotificationPosted(
            sbn("com.whatsapp", messageKey, Notification.CATEGORY_MESSAGE, title = "Friend"),
            rankingMap,
        )
        service.onNotificationPosted(
            sbn("com.whatsapp", missedKey, Notification.CATEGORY_MISSED_CALL, title = "Friend"),
            rankingMap,
        )

        awaitUntil { cancelledKeys.contains(missedKey) }
        drainMainLooper()

        assertEquals(listOf(missedKey), cancelledKeys.toList())
        assertFalse("group summary must never be cancelled", summaryKey in cancelledKeys)
        assertFalse("message child must never be cancelled", messageKey in cancelledKeys)
        assertEquals(1, db.commsEventDao().all().size)
    }

    // Mutant: dismiss during normal internet, dismiss CATEGORY_CALL, or dismiss always-allowed / dialer notices.
    @Test
    fun `leaves post-resume calls, active calls, always-allowed apps, and phone dialer untouched`() = runBlocking {
        // Active call during Pause Internet (CATEGORY_CALL) must never be dismissed.
        service.onNotificationPosted(
            sbn("com.whatsapp", "0|com.whatsapp|301|call|10123", Notification.CATEGORY_CALL),
            rankingMap,
        )
        // Always-allowed app during Pause Internet must never be dismissed.
        alwaysAllowed = listOf("org.telegram.messenger")
        service.onNotificationPosted(
            sbn("org.telegram.messenger", "0|org.telegram.messenger|302|missed|10123", Notification.CATEGORY_MISSED_CALL),
            rankingMap,
        )
        // Platform dialer & phone app during Pause Internet must never be dismissed.
        service.onNotificationPosted(
            sbn("com.google.android.dialer", "0|com.google.android.dialer|303|missed|1000", Notification.CATEGORY_MISSED_CALL),
            rankingMap,
        )
        service.onNotificationPosted(
            sbn("com.android.phone", "0|com.android.phone|304|missed|1001", Notification.CATEGORY_MISSED_CALL),
            rankingMap,
        )
        // After internet resumes, a WhatsApp missed call is still recorded for the parent and NOT dismissed.
        internetPaused = false
        val postResumeKey = "0|com.whatsapp|305|missed|10123"
        service.onNotificationPosted(
            sbn("com.whatsapp", postResumeKey, Notification.CATEGORY_MISSED_CALL, title = "Aunt"),
            rankingMap,
        )
        awaitUntil { db.commsEventDao().all().any { it.number == "Aunt" } }
        repeat(5) {
            drainMainLooper()
            delay(15)
        }

        assertTrue("none of these notices may be dismissed: $cancelledKeys", cancelledKeys.isEmpty())
    }

    // Mutant: read notification extras/text in missedCallNoticeOf, or include package/contact/text in the dismissal log.
    @Test
    fun `missedCallNoticeOf reads zero notification extras and default log contains only a count`() {
        val throwingExtras = Mockito.mock(Bundle::class.java) { inv ->
            throw AssertionError("dismissal path must not read notification extras (${inv.method.name})")
        }
        val notice = NotificationCaptureService.missedCallNoticeOf(
            sbn(
                pkg = "org.telegram.messenger",
                key = "0|org.telegram.messenger|401|null|10123",
                category = Notification.CATEGORY_MISSED_CALL,
                extrasOverride = throwingExtras,
            ),
        )
        assertEquals("org.telegram.messenger", notice.packageId)
        assertEquals(Notification.CATEGORY_MISSED_CALL, notice.category)
        assertFalse(notice.isGroupSummary)

        // Source-level check: the default dismissCountLogger logs only the count, never package/key/text/contact.
        var dir: File? = File(System.getProperty("user.dir")!!).absoluteFile
        val path = "app/src/full/java/com/familyshield/agent/services/NotificationCaptureService.kt"
        while (dir != null && !File(dir, path).isFile) dir = dir.parentFile
        val src = File(dir!!, path).readText()
        val loggerBlock = src.substringAfter("internal var dismissCountLogger").substringBefore("\n    }")
        assertTrue(loggerBlock.contains("paused_missed_call_dismissed count=\$count"))
        assertFalse(loggerBlock.contains("package"))
        assertFalse(loggerBlock.contains("title"))
        assertFalse(loggerBlock.contains("text"))
        assertFalse(loggerBlock.contains("contact"))
    }
}
