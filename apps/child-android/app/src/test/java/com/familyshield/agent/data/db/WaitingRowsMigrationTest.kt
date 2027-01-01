package com.familyshield.agent.data.db

import android.app.Application
import android.database.sqlite.SQLiteDatabase
import androidx.room.Room
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Real files of the two versions that a build from main can have left, opened by Room, which compares every table with the code. The app would answer a mismatch by
 * emptying the database, so it must show here.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class WaitingRowsMigrationTest {
    @Test
    fun `what waits is still there after the update from 9, and says that nobody knows whose it is`() = check(9, VERSION_9 + ROWS)

    @Test
    fun `the same from 10`() = check(10, VERSION_9 + SENDER_COLUMN + ROWS + "UPDATE `pending_scans` SET `senderIsService` = 1")

    /** Whoever reads the queue of messages must not meet a row of another kind (ADR-0076). */
    @Test
    fun `a message preview is no part of the queue of messages`() = runBlocking {
        val db = Room.inMemoryDatabaseBuilder(RuntimeEnvironment.getApplication(), FamilyShieldDatabase::class.java).allowMainThreadQueries().build()
        val dao = db.pendingScanDao()
        val message = PendingScanEntity(app = "whatsapp", contact = "A", text = "message", source = "screen", createdAt = 1, scanScope = "s")
        dao.insert(message.copy(text = "preview", previewToken = "t", previewEpoch = 1))
        dao.insert(message)
        assertEquals(listOf("message"), dao.oldestForScope("s", 10).map { it.text })
        assertEquals(listOf("message"), dao.newestForScope("s", 10, 10).map { it.text })
        dao.deleteForAppUpTo("whatsapp", 10)
        assertEquals(listOf("preview"), dao.oldest(10).map { it.text })
        dao.insert(message)
        dao.deleteForApp("whatsapp")
        assertEquals(listOf("preview"), dao.oldest(10).map { it.text })
        db.close()
    }

    private fun check(version: Int, content: List<String>) = runBlocking {
        val context = RuntimeEnvironment.getApplication()
        val file = context.getDatabasePath("upgrade.db").apply { parentFile!!.mkdirs() }
        SQLiteDatabase.openOrCreateDatabase(file, null).use { old ->
            content.forEach(old::execSQL)
            old.version = version
        }
        val db = Room.databaseBuilder(context, FamilyShieldDatabase::class.java, "upgrade.db")
            .allowMainThreadQueries()
            .addMigrations(
                FamilyShieldDatabase.MIGRATION_9_10,
                FamilyShieldDatabase.MIGRATION_10_12,
                FamilyShieldDatabase.MIGRATION_12_13,
            )
            .build()
        val line = db.pendingScanDao().oldest(10).single()
        assertEquals("hello" to "child-A:A", line.text to line.scanScope)
        assertNull(line.consentPeriod)
        assertNull(line.planVersion)
        assertNull(line.eventId)
        assertNull(line.maybeReadSince)
        assertNull(line.writtenAt)
        assertNull(line.previewToken)
        assertEquals(if (version == 9) null else true, line.senderIsService)
        assertEquals(1, db.pendingPingDao().count())
        val call = db.commsEventDao().all().single()
        assertEquals("+971500000001", call.number)
        assertNull(call.scanScope)
        assertNull(call.planVersion)
        assertNull(call.readAt)
        assertNull(db.usageEventDao().since(0).single().scanScope)
        assertEquals(0, db.pendingSearchDao().count())
        // Another value under the same number would make a later build empty the database.
        db.openHelper.readableDatabase.query("SELECT identity_hash FROM room_master_table").use {
            it.moveToFirst()
            assertEquals(CHECK_VALUE_13, it.getString(0))
        }
        assertEquals(7L, db.agentStateDao().get("telemetry_watermark"))
        db.close()
    }

    private companion object {
        /** From the code Room generated for version 9. */
        val VERSION_9 = listOf(
            "CREATE TABLE `pending_pings` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `lat` REAL NOT NULL, `lng` REAL NOT NULL, `accuracyM` REAL NOT NULL, `timestamp` INTEGER NOT NULL)",
            "CREATE TABLE `usage_events` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `packageId` TEXT NOT NULL, `timestamp` INTEGER NOT NULL)",
            "CREATE TABLE `agent_state` (`key` TEXT NOT NULL, `valueLong` INTEGER NOT NULL, PRIMARY KEY(`key`))",
            "CREATE TABLE `comms_events` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `type` TEXT NOT NULL, `number` TEXT NOT NULL, `direction` TEXT NOT NULL, `durationSec` INTEGER, `bodyPreview` TEXT, `timestamp` INTEGER NOT NULL, `source` TEXT, `durationApprox` INTEGER NOT NULL)",
            "CREATE TABLE `pending_scans` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `app` TEXT NOT NULL, `contact` TEXT, `text` TEXT NOT NULL, `source` TEXT NOT NULL, `createdAt` INTEGER NOT NULL, `attempts` INTEGER NOT NULL, `contactUncertain` INTEGER NOT NULL, `secondCopy` INTEGER NOT NULL, `direction` TEXT, `scanScope` TEXT)",
            "CREATE TABLE `sms_harvest_occurrences` (`stage` TEXT NOT NULL, `occurrenceId` TEXT NOT NULL, `committedAtMs` INTEGER NOT NULL, PRIMARY KEY(`stage`, `occurrenceId`))",
        )
        const val SENDER_COLUMN = "ALTER TABLE `pending_scans` ADD COLUMN `senderIsService` INTEGER"
        const val CHECK_VALUE_13 = "d6036f9cd0d2b058a09e7c41306a9be0"
        val ROWS = listOf(
            "INSERT INTO `pending_pings` (`lat`,`lng`,`accuracyM`,`timestamp`) VALUES (1.0, 2.0, 3.0, 4)",
            "INSERT INTO `usage_events` (`packageId`,`timestamp`) VALUES ('app', 5)",
            "INSERT INTO `agent_state` VALUES ('telemetry_watermark', 7)",
            "INSERT INTO `comms_events` (`type`,`number`,`direction`,`timestamp`,`durationApprox`) VALUES ('call', '+971500000001', 'incoming', 6, 0)",
            "INSERT INTO `pending_scans` (`app`,`text`,`source`,`createdAt`,`attempts`,`contactUncertain`,`secondCopy`,`scanScope`) VALUES ('whatsapp', 'hello', 'screen', 8, 0, 0, 0, 'child-A:A')",
        )
    }
}
