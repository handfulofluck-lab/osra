package com.familyshield.agent.data.db

import android.app.Application
import android.database.sqlite.SQLiteDatabase
import com.familyshield.agent.di.StorageModule
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * A phone with database number 9, exactly as Room wrote it, gets the new app. Every other test starts with a new
 * database, so without this row a column without its step stays green and an updated phone can't open its data.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class UpdateFromNineTest {
    @Test
    fun `a phone with number 9 opens its database after the update and keeps what waits`() = runBlocking {
        val app = RuntimeEnvironment.getApplication()
        val file = app.getDatabasePath(DB_NAME).also { it.parentFile!!.mkdirs() }
        SQLiteDatabase.openOrCreateDatabase(file, null).use { old ->
            NINE.forEach(old::execSQL)
            old.execSQL(
                "INSERT INTO pending_scans (app, contact, text, source, createdAt, attempts, contactUncertain, secondCopy, direction, scanScope) " +
                    "VALUES ('whatsapp', 'Peer', 'hello', 'notification', 1000, 1, 1, 0, NULL, 'child:device')",
            )
            old.version = 9
        }
        val db = StorageModule.provideDatabase(app)
        try {
            val row = db.pendingScanDao().oldest(10).single()
            assertEquals(listOf("whatsapp", "Peer", "hello", "child:device", 1000L, 1), listOf(row.app, row.contact, row.text, row.scanScope, row.createdAt, row.attempts))
            assertEquals("an old line says nothing about its times", listOf(null, null), listOf(row.maybeReadSince, row.writtenAt))
        } finally {
            db.close()
        }
    }

    private companion object {
        const val DB_NAME = "familyshield.db"

        /** From the class Room generated for number 9. Never change it. */
        val NINE = listOf(
            "CREATE TABLE `pending_pings` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `lat` REAL NOT NULL, `lng` REAL NOT NULL, `accuracyM` REAL NOT NULL, `timestamp` INTEGER NOT NULL)",
            "CREATE TABLE `usage_events` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `packageId` TEXT NOT NULL, `timestamp` INTEGER NOT NULL)",
            "CREATE TABLE `agent_state` (`key` TEXT NOT NULL, `valueLong` INTEGER NOT NULL, PRIMARY KEY(`key`))",
            "CREATE TABLE `comms_events` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `type` TEXT NOT NULL, `number` TEXT NOT NULL, `direction` TEXT NOT NULL, `durationSec` INTEGER, `bodyPreview` TEXT, `timestamp` INTEGER NOT NULL, `source` TEXT, `durationApprox` INTEGER NOT NULL)",
            "CREATE TABLE `pending_scans` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `app` TEXT NOT NULL, `contact` TEXT, `text` TEXT NOT NULL, `source` TEXT NOT NULL, `createdAt` INTEGER NOT NULL, `attempts` INTEGER NOT NULL, `contactUncertain` INTEGER NOT NULL, `secondCopy` INTEGER NOT NULL, `direction` TEXT, `scanScope` TEXT)",
            "CREATE TABLE `sms_harvest_occurrences` (`stage` TEXT NOT NULL, `occurrenceId` TEXT NOT NULL, `committedAtMs` INTEGER NOT NULL, PRIMARY KEY(`stage`, `occurrenceId`))",
            "CREATE TABLE room_master_table (id INTEGER PRIMARY KEY,identity_hash TEXT)",
            "INSERT OR REPLACE INTO room_master_table (id,identity_hash) VALUES(42, '789d04e33fecb4f34db304f0bb73e1f5')",
        )
    }
}
