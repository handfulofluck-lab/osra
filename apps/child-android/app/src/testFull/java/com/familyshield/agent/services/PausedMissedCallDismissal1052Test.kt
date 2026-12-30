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
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.CompletableDeferred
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
 * Verifies all five acceptance conditions from issue #1052 plus security/race review findings on #2570:
 * 1. Parent's record is written to Room BEFORE shade dismissal is requested; if writing fails (or no
 *    parent record is written, e.g. call list off or untracked app), the notice stays and a write
 *    failure logs only a count.
 * 2. Only `CATEGORY_MISSED_CALL` for a positive-allowlisted monitored chat app while internet is paused;
 *    never unknown/caller-ID apps, always-allowed apps, phone/dialer, or emergency apps.
 * 3. Async replacement on the same key (ongoing call, message, group summary), removal before save
 *    completion, resume-before-completion, or unavailable `activeNotifications` all abort dismissal
 *    with zero cancellation and zero dismissal count; unchanged delayed control succeeds.
 * 4. Group summary (`FLAG_GROUP_SUMMARY`) stays intact when a single child missed-call notice is dismissed.
 * 5. No notification text is read by the dismissal path, and logs emit only counts.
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

    private val activeNotices = ConcurrentHashMap<String, StatusBarNotification>()
    private var activeNoticesUnavailable = false
    private val cancelledKeys = CopyOnWriteArrayList<String>()
    private val loggedDismissCounts = CopyOnWriteArrayList<Int>()
    private val loggedWriteFailureCounts = CopyOnWriteArrayList<Int>()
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
        comms.callWriteFailureLogger = { count -> loggedWriteFailureCounts.add(count) }

        // Build without `.create()` so Robolectric attaches the plain Application base context
        // without triggering Hilt's GeneratedComponentManager lookup on `Application::class`.
        service = Robolectric.buildService(NotificationCaptureService::class.java).get()
        service.queue = queue
        service.consentState = consent
        service.comms = comms
        service.rules = rules
        service.packageFacts = object : PackageFacts {
            override fun isSystemApp(pkg: String): Boolean = pkg == "com.android.phone"
            override fun dialerRoleHolders(): Set<String> = setOf("com.google.android.dialer")
            override fun homePackages(): Set<String> = setOf("com.android.launcher3")
        }
        service.activeNoticesProvider = {
            if (activeNoticesUnavailable) null else activeNotices.values.toTypedArray()
        }
        service.noticeCanceller = { key ->
            cancelledKeys.add(key)
            activeNotices.remove(key)
        }
        service.dismissCountLogger = { count -> loggedDismissCounts.add(count) }
    }

    @After
    fun tearDown() {
        comms.beforeCallInsertForTest = null
        service.onDestroy()
        db.close()
    }

    private fun sbn(
        pkg: String,
        key: String,
        category: String?,
        title: String? = "Alex",
        text: String? = "Missed voice call",
        flags: Int = 0,
        clearable: Boolean = true,
        postTime: Long = 1_700_000_000_000L,
    ): StatusBarNotification {
        val extras = Bundle().apply {
            if (title != null) putCharSequence(Notification.EXTRA_TITLE, title)
            if (text != null) putCharSequence(Notification.EXTRA_TEXT, text)
        }
        val n = Notification().apply {
            this.category = category
            this.flags = flags
            this.extras = extras
        }
        return mockWith { name, _ ->
            when (name) {
                "getPackageName" -> pkg
                "getKey" -> key
                "getNotification" -> n
                "isClearable" -> clearable
                "getPostTime" -> postTime
                else -> null
            }
        }
    }

    private fun postNotice(notice: StatusBarNotification) {
        activeNotices[notice.key] = notice
        service.onNotificationPosted(notice, rankingMap)
    }

    private fun removeNotice(notice: StatusBarNotification) {
        activeNotices.remove(notice.key)
        service.onNotificationRemoved(notice, rankingMap)
    }

    private fun drainMain() {
        Shadows.shadowOf(Looper.getMainLooper()).idle()
    }

    private suspend fun awaitUntil(timeoutMs: Long = 3_000L, condition: suspend () -> Boolean) {
        withTimeout(timeoutMs) {
            while (!condition()) {
                drainMain()
                delay(15)
            }
        }
    }

    // Mutant: cancel notification before Room insert commits, or dismiss when call list is off / untracked app / unknown caller-ID app.
    @Test
    fun `writes parent missed-call record first then dismisses and keeps untracked and unknown-app notices`() = runBlocking {
        var rowsPresentAtCancel = -1
        val missedKey = "0|com.whatsapp|10|null|10001"
        service.noticeCanceller = { key ->
            rowsPresentAtCancel = runBlocking { db.commsEventDao().all().size }
            cancelledKeys.add(key)
            activeNotices.remove(key)
        }

        // 1. Tracked WhatsApp missed call while paused: Room row must exist before cancel runs.
        postNotice(
            sbn(
                pkg = "com.whatsapp",
                key = missedKey,
                category = Notification.CATEGORY_MISSED_CALL,
                title = "Alex",
                text = "Missed voice call",
            ),
        )
        awaitUntil { cancelledKeys.contains(missedKey) }

        val rows = db.commsEventDao().all()
        assertEquals(1, rows.size)
        assertEquals("missed", rows[0].direction)
        assertEquals("Alex", rows[0].number)
        assertEquals(1, rowsPresentAtCancel)
        assertEquals(listOf(missedKey), cancelledKeys.toList())
        assertEquals(listOf(1), loggedDismissCounts.toList())

        // 2. Untracked chat app (Telegram, no parent record) must stay.
        postNotice(
            sbn(
                pkg = "org.telegram.messenger",
                key = "0|org.telegram.messenger|11|null|10002",
                category = Notification.CATEGORY_MISSED_CALL,
            ),
        )
        // 3. Unknown third-party caller-ID app must stay.
        postNotice(
            sbn(
                pkg = "com.truecaller",
                key = "0|com.truecaller|12|null|10003",
                category = Notification.CATEGORY_MISSED_CALL,
            ),
        )
        // 4. WhatsApp when parent turned Calls & Texts list OFF (NOT_TRACKED) must stay.
        callListEnabled = false
        postNotice(
            sbn(
                pkg = "com.whatsapp",
                key = "0|com.whatsapp|13|null|10001",
                category = Notification.CATEGORY_MISSED_CALL,
                title = "Sam",
            ),
        )
        delay(120)
        drainMain()

        assertEquals(listOf(missedKey), cancelledKeys.toList())
        assertEquals(listOf(1), loggedDismissCounts.toList())
    }

    // Mutant: dismiss the notice even when CommsLogger.recordCall fails to write to Room, or omit the count-only failure log.
    @Test
    fun `keeps WhatsApp missed-call notice and logs failure count when writing the parent record fails`() = runBlocking {
        // Force a real SQLite insert failure inside Room's `comms_events` table.
        db.openHelper.writableDatabase.execSQL(
            "CREATE TRIGGER fail_comms_insert BEFORE INSERT ON comms_events " +
                "BEGIN SELECT RAISE(ABORT, 'disk full'); END",
        )

        val missedKey = "0|com.whatsapp|11|null|10001"
        postNotice(
            sbn(
                pkg = "com.whatsapp",
                key = missedKey,
                category = Notification.CATEGORY_MISSED_CALL,
                title = "Alex",
                text = "Missed voice call",
            ),
        )
        awaitUntil { loggedWriteFailureCounts.isNotEmpty() }
        delay(120)
        drainMain()

        assertTrue("notice must stay when writing the parent record fails", cancelledKeys.isEmpty())
        assertTrue("no dismissal count must be logged when write fails", loggedDismissCounts.isEmpty())
        assertEquals("count-only write-failure log must fire once", listOf(1), loggedWriteFailureCounts.toList())
        assertTrue("no row should be present after aborted insert", db.commsEventDao().all().isEmpty())
    }

    // Mutant: also dismiss FLAG_GROUP_SUMMARY or CATEGORY_MESSAGE when removing one missed-call child.
    @Test
    fun `keeps group summary and message notices intact when removing one missed-call child notice`() = runBlocking {
        val summaryKey = "0|com.whatsapp|1|summary|10001"
        val messageKey = "0|com.whatsapp|2|msg|10001"
        val missedKey = "0|com.whatsapp|3|missed|10001"

        postNotice(
            sbn(
                pkg = "com.whatsapp",
                key = summaryKey,
                category = Notification.CATEGORY_MISSED_CALL,
                title = null,
                text = "2 notifications",
                flags = Notification.FLAG_GROUP_SUMMARY,
            ),
        )
        postNotice(
            sbn(
                pkg = "com.whatsapp",
                key = messageKey,
                category = Notification.CATEGORY_MESSAGE,
                title = "Alex",
                text = "Hello",
            ),
        )
        postNotice(
            sbn(
                pkg = "com.whatsapp",
                key = missedKey,
                category = Notification.CATEGORY_MISSED_CALL,
                title = "Alex",
                text = "Missed voice call",
            ),
        )
        awaitUntil { cancelledKeys.contains(missedKey) }
        delay(100)
        drainMain()

        assertEquals(listOf(missedKey), cancelledKeys.toList())
        assertFalse("group summary must never be cancelled", summaryKey in cancelledKeys)
        assertFalse("message notice must never be cancelled", messageKey in cancelledKeys)
        assertEquals(1, db.commsEventDao().all().size)
    }

    // Mutant: dismiss using the stale initial snapshot when the same key is replaced before save completes.
    @Test
    fun `delayed save keeps notice when same key is replaced by ongoing call, message, or group summary before completion`() = runBlocking {
        val replacements = listOf(
            Triple("ongoing-call", Notification.CATEGORY_CALL, Notification.FLAG_ONGOING_EVENT),
            Triple("message", Notification.CATEGORY_MESSAGE, 0),
            Triple("group-summary", Notification.CATEGORY_MISSED_CALL, Notification.FLAG_GROUP_SUMMARY),
        )
        for ((index, spec) in replacements.withIndex()) {
            val (label, replacementCategory, replacementFlags) = spec
            val key = "0|com.whatsapp|30$index|samekey|10001"
            val insertEntered = CompletableDeferred<Unit>()
            val allowInsert = CompletableDeferred<Unit>()
            comms.beforeCallInsertForTest = {
                insertEntered.complete(Unit)
                allowInsert.await()
            }

            postNotice(
                sbn(
                    pkg = "com.whatsapp",
                    key = key,
                    category = Notification.CATEGORY_MISSED_CALL,
                    title = "Alex $label",
                    text = "Missed voice call",
                ),
            )
            withTimeout(3_000L) { insertEntered.await() }

            // Replace the same key while the Room insert is still in flight.
            postNotice(
                sbn(
                    pkg = "com.whatsapp",
                    key = key,
                    category = replacementCategory,
                    title = if (replacementFlags == Notification.FLAG_GROUP_SUMMARY) null else "Alex $label",
                    text = "Replaced ($label)",
                    flags = replacementFlags,
                    clearable = replacementFlags != Notification.FLAG_ONGOING_EVENT,
                ),
            )
            allowInsert.complete(Unit)
            val expectedRows = index + 1
            awaitUntil { db.commsEventDao().all().size >= expectedRows }
            delay(100)
            drainMain()

            assertTrue("replacement ($label) on same key must not be cancelled", cancelledKeys.isEmpty())
            assertTrue("replacement ($label) must not increment dismissal count", loggedDismissCounts.isEmpty())
        }
        comms.beforeCallInsertForTest = null
    }

    // Mutant: skip removal invalidation, skip live activeNotifications check, skip resume re-check, or break unchanged control.
    @Test
    fun `delayed save handles removal, uncertain live state, resume-before-completion, and unchanged control`() = runBlocking {
        // Case A: key removed before save completes -> no cancellation, no dismissal count.
        run {
            val key = "0|com.whatsapp|401|removed|10001"
            val insertEntered = CompletableDeferred<Unit>()
            val allowInsert = CompletableDeferred<Unit>()
            comms.beforeCallInsertForTest = {
                insertEntered.complete(Unit)
                allowInsert.await()
            }
            val initial = sbn(pkg = "com.whatsapp", key = key, category = Notification.CATEGORY_MISSED_CALL, title = "Removed")
            postNotice(initial)
            withTimeout(3_000L) { insertEntered.await() }
            removeNotice(initial)
            allowInsert.complete(Unit)
            awaitUntil { db.commsEventDao().all().size >= 1 }
            delay(100)
            drainMain()
            assertTrue("removed key must not be cancelled", cancelledKeys.isEmpty())
            assertTrue("removed key must not log dismissal count", loggedDismissCounts.isEmpty())
        }

        // Case B: live activeNotifications unavailable (uncertain) -> keep notice, no cancellation, no count.
        run {
            val key = "0|com.whatsapp|402|uncertain|10001"
            val insertEntered = CompletableDeferred<Unit>()
            val allowInsert = CompletableDeferred<Unit>()
            comms.beforeCallInsertForTest = {
                insertEntered.complete(Unit)
                allowInsert.await()
            }
            postNotice(sbn(pkg = "com.whatsapp", key = key, category = Notification.CATEGORY_MISSED_CALL, title = "Uncertain"))
            withTimeout(3_000L) { insertEntered.await() }
            activeNoticesUnavailable = true
            allowInsert.complete(Unit)
            awaitUntil { db.commsEventDao().all().size >= 2 }
            delay(100)
            drainMain()
            assertTrue("uncertain live state must keep notice", cancelledKeys.isEmpty())
            assertTrue("uncertain live state must not log count", loggedDismissCounts.isEmpty())
            activeNoticesUnavailable = false
        }

        // Case C: internet resumed before save completes -> keep notice, no cancellation, no count.
        run {
            val key = "0|com.whatsapp|403|resumed|10001"
            val insertEntered = CompletableDeferred<Unit>()
            val allowInsert = CompletableDeferred<Unit>()
            comms.beforeCallInsertForTest = {
                insertEntered.complete(Unit)
                allowInsert.await()
            }
            postNotice(sbn(pkg = "com.whatsapp", key = key, category = Notification.CATEGORY_MISSED_CALL, title = "Resumed"))
            withTimeout(3_000L) { insertEntered.await() }
            internetPaused = false
            allowInsert.complete(Unit)
            awaitUntil { db.commsEventDao().all().size >= 3 }
            delay(100)
            drainMain()
            assertTrue("resume before completion must keep notice", cancelledKeys.isEmpty())
            assertTrue("resume before completion must not log count", loggedDismissCounts.isEmpty())
            internetPaused = true
        }

        // Case D: live active list swapped to a different postTime (or missing postTime <= 0)
        // WITHOUT a second onNotificationPosted callback -> old token still matches, but postTime check aborts.
        run {
            val key = "0|com.whatsapp|404|posttime-diff|10001"
            val insertEntered = CompletableDeferred<Unit>()
            val allowInsert = CompletableDeferred<Unit>()
            comms.beforeCallInsertForTest = {
                insertEntered.complete(Unit)
                allowInsert.await()
            }
            postNotice(
                sbn(
                    pkg = "com.whatsapp",
                    key = key,
                    category = Notification.CATEGORY_MISSED_CALL,
                    title = "TimeDiff",
                    postTime = 1_000L,
                ),
            )
            withTimeout(3_000L) { insertEntered.await() }
            // Swap ONLY the live list entry without firing onNotificationPosted.
            activeNotices[key] = sbn(
                pkg = "com.whatsapp",
                key = key,
                category = Notification.CATEGORY_MISSED_CALL,
                title = "TimeDiff",
                postTime = 2_000L,
            )
            allowInsert.complete(Unit)
            awaitUntil { db.commsEventDao().all().size >= 4 }
            delay(100)
            drainMain()
            assertTrue("different live postTime must keep notice", cancelledKeys.isEmpty())
            assertTrue("different live postTime must not log count", loggedDismissCounts.isEmpty())
        }

        // Case E: missing/zero postTime on original or live notice -> keep notice, 0 cancellations, 0 counts.
        run {
            val key = "0|com.whatsapp|405|posttime-missing|10001"
            val insertEntered = CompletableDeferred<Unit>()
            val allowInsert = CompletableDeferred<Unit>()
            comms.beforeCallInsertForTest = {
                insertEntered.complete(Unit)
                allowInsert.await()
            }
            postNotice(
                sbn(
                    pkg = "com.whatsapp",
                    key = key,
                    category = Notification.CATEGORY_MISSED_CALL,
                    title = "TimeMissing",
                    postTime = 1_000L,
                ),
            )
            withTimeout(3_000L) { insertEntered.await() }
            activeNotices[key] = sbn(
                pkg = "com.whatsapp",
                key = key,
                category = Notification.CATEGORY_MISSED_CALL,
                title = "TimeMissing",
                postTime = 0L,
            )
            allowInsert.complete(Unit)
            awaitUntil { db.commsEventDao().all().size >= 5 }
            delay(100)
            drainMain()
            assertTrue("missing live postTime must keep notice", cancelledKeys.isEmpty())
            assertTrue("missing live postTime must not log count", loggedDismissCounts.isEmpty())
        }

        // Case F: original notice missing postTime (0L) -> keep notice, 0 cancellations, 0 counts.
        run {
            val key = "0|com.whatsapp|406|orig-posttime-missing|10001"
            val insertEntered = CompletableDeferred<Unit>()
            val allowInsert = CompletableDeferred<Unit>()
            comms.beforeCallInsertForTest = {
                insertEntered.complete(Unit)
                allowInsert.await()
            }
            postNotice(
                sbn(
                    pkg = "com.whatsapp",
                    key = key,
                    category = Notification.CATEGORY_MISSED_CALL,
                    title = "OrigTimeMissing",
                    postTime = 0L,
                ),
            )
            withTimeout(3_000L) { insertEntered.await() }
            allowInsert.complete(Unit)
            awaitUntil { db.commsEventDao().all().size >= 6 }
            delay(100)
            drainMain()
            assertTrue("missing original postTime must keep notice", cancelledKeys.isEmpty())
            assertTrue("missing original postTime must not log count", loggedDismissCounts.isEmpty())
        }

        // Case G: unchanged delayed-save control -> Room row commits, then cancels and logs count = 1.
        run {
            val key = "0|com.whatsapp|407|control|10001"
            val insertEntered = CompletableDeferred<Unit>()
            val allowInsert = CompletableDeferred<Unit>()
            comms.beforeCallInsertForTest = {
                insertEntered.complete(Unit)
                allowInsert.await()
            }
            postNotice(
                sbn(
                    pkg = "com.whatsapp",
                    key = key,
                    category = Notification.CATEGORY_MISSED_CALL,
                    title = "Control",
                    postTime = 1_000L,
                ),
            )
            withTimeout(3_000L) { insertEntered.await() }
            drainMain()
            assertTrue("must not cancel while save is still pending", cancelledKeys.isEmpty())

            allowInsert.complete(Unit)
            awaitUntil { cancelledKeys.contains(key) }
            assertEquals(7, db.commsEventDao().all().size)
            assertEquals(listOf(key), cancelledKeys.toList())
            assertEquals(listOf(1), loggedDismissCounts.toList())
        }
        comms.beforeCallInsertForTest = null
    }

    // Mutant: dismiss ongoing CATEGORY_CALL notices during pause or missed-call notices after internet resumes.
    @Test
    fun `leaves ongoing call notices during pause and missed-call notices after resume untouched`() = runBlocking {
        // Ongoing call notice while paused (separate from A33 live-call test across resume).
        postNotice(
            sbn(
                pkg = "com.whatsapp",
                key = "0|com.whatsapp|20|active|10001",
                category = Notification.CATEGORY_CALL,
                title = "Alex",
                text = "Ongoing voice call",
                flags = Notification.FLAG_ONGOING_EVENT,
                clearable = false,
            ),
        )
        // Resume internet, then post a missed-call notice (separate from A33 deliberate new call after resume).
        internetPaused = false
        postNotice(
            sbn(
                pkg = "com.whatsapp",
                key = "0|com.whatsapp|21|after|10001",
                category = Notification.CATEGORY_MISSED_CALL,
                title = "Alex",
                text = "Missed voice call",
            ),
        )
        awaitUntil { db.commsEventDao().all().isNotEmpty() }
        delay(120)
        drainMain()

        assertTrue("ongoing calls and post-resume notices must never be cancelled", cancelledKeys.isEmpty())
        assertTrue("no dismissal count must be logged", loggedDismissCounts.isEmpty())
    }

    // Mutant: read notification extras/title/text in missedCallNoticeOf or log non-count fields in dismiss/failure loggers.
    @Test
    fun `missedCallNoticeOf reads zero notification extras and source logs only counts`() {
        val throwingExtras = Mockito.mock(Bundle::class.java) {
            throw AssertionError("missedCallNoticeOf must never read notification extras")
        }
        val n = Notification().apply {
            category = Notification.CATEGORY_MISSED_CALL
            flags = 0
            extras = throwingExtras
        }
        val noticeSbn = mockWith<StatusBarNotification> { name, _ ->
            when (name) {
                "getPackageName" -> "com.whatsapp"
                "getKey" -> "0|com.whatsapp|99|null|10001"
                "getNotification" -> n
                "isClearable" -> true
                "getPostTime" -> 1_234L
                else -> null
            }
        }

        val extracted = NotificationCaptureService.missedCallNoticeOf(noticeSbn)
        assertEquals("com.whatsapp", extracted.packageId)
        assertEquals("0|com.whatsapp|99|null|10001", extracted.key)
        assertEquals(Notification.CATEGORY_MISSED_CALL, extracted.category)
        assertFalse(extracted.isGroupSummary)
        assertTrue(extracted.isClearable)
        assertFalse(extracted.isOngoing)
        assertEquals(1_234L, extracted.postTimeMs)

        val serviceSource = File("src/full/java/com/familyshield/agent/services/NotificationCaptureService.kt").readText()
        assertTrue(
            "service must log only the requested dismissal count",
            serviceSource.contains("Log.i(TAG, \"paused_missed_call_dismiss_requested count=\$count\")"),
        )
        val commsSource = File("src/full/java/com/familyshield/agent/comms/CommsLogger.kt").readText()
        assertTrue(
            "CommsLogger must log only the call write failure count",
            commsSource.contains("Log.w(TAG, \"call_record_write_failed count=\$count\")"),
        )
    }
}
