package com.familyshield.agent.data.db

import androidx.room.Database
import androidx.room.RoomDatabase
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

/** Room database for unsent location pings, usage events, comms events, pending scans and agent watermarks. */
@Database(
    entities = [
        PendingPingEntity::class,
        UsageEventEntity::class,
        AgentStateEntity::class,
        CommsEventEntity::class,
        PendingScanEntity::class,
        SmsHarvestOccurrenceEntity::class,
        PreviewBeginningEntity::class,
        PreviewTimeEntity::class,
        PendingSearchEntity::class,
    ],
    version = 13,
    exportSchema = false,
)
abstract class FamilyShieldDatabase : RoomDatabase() {

    /** DAO for unsent location pings. */
    abstract fun pendingPingDao(): PendingPingDao

    /** DAO for raw usage events. */
    abstract fun usageEventDao(): UsageEventDao

    /** DAO for agent key/value state. */
    abstract fun agentStateDao(): AgentStateDao

    /** DAO for unsent call/SMS events (Feature #6). */
    abstract fun commsEventDao(): CommsEventDao

    /** DAO for the durable scan queue (plan 2.6). */
    abstract fun pendingScanDao(): PendingScanDao

    /** Waiting searches (ADR-0094). */
    abstract fun pendingSearchDao(): PendingSearchDao

    companion object {
        /** Plan 2.6: adds `pending_scans`; nothing else changes, so the existing rows are kept. */
        val MIGRATION_2_3: Migration = object : Migration(2, 3) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS `pending_scans` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, " +
                        "`app` TEXT NOT NULL, `contact` TEXT, `text` TEXT NOT NULL, `source` TEXT NOT NULL, " +
                        "`createdAt` INTEGER NOT NULL, `attempts` INTEGER NOT NULL)",
                )
            }
        }

        /**
         * Roadmap 4.5: `comms_events` learns about a call we did not time.
         *
         * Two columns are added and `durationSec` becomes **nullable**, because a WhatsApp call that was never
         * answered has no length and `0` on the wire reads as a call that connected and ended instantly. SQLite
         * cannot relax `NOT NULL` in place, so the table is rebuilt around the same rows: a queued call or SMS
         * that has not been uploaded yet survives the upgrade, including its `id`.
         */
        val MIGRATION_3_4: Migration = object : Migration(3, 4) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE `comms_events` ADD COLUMN `source` TEXT")
                db.execSQL("ALTER TABLE `comms_events` ADD COLUMN `durationApprox` INTEGER NOT NULL DEFAULT 0")
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS `comms_events_new` (" +
                        "`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `type` TEXT NOT NULL, " +
                        "`number` TEXT NOT NULL, `direction` TEXT NOT NULL, `durationSec` INTEGER, " +
                        "`bodyPreview` TEXT, `timestamp` INTEGER NOT NULL, `source` TEXT, " +
                        "`durationApprox` INTEGER NOT NULL)",
                )
                db.execSQL(
                    "INSERT INTO `comms_events_new` " +
                        "(`id`,`type`,`number`,`direction`,`durationSec`,`bodyPreview`,`timestamp`,`source`,`durationApprox`) " +
                        "SELECT `id`,`type`,`number`,`direction`,`durationSec`,`bodyPreview`,`timestamp`,`source`,`durationApprox` " +
                        "FROM `comms_events`",
                )
                db.execSQL("DROP TABLE `comms_events`")
                db.execSQL("ALTER TABLE `comms_events_new` RENAME TO `comms_events`")
            }
        }

        val MIGRATION_4_5: Migration = object : Migration(4, 5) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE `pending_scans` ADD COLUMN `contactUncertain` INTEGER NOT NULL DEFAULT 0")
            }
        }

        /** #1435: adds `sms_harvest_occurrences` for atomic crash-consistent SMS harvest idempotency. */
        val MIGRATION_5_6: Migration = object : Migration(5, 6) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS `sms_harvest_occurrences` (" +
                        "`stage` TEXT NOT NULL, `occurrenceId` TEXT NOT NULL, `committedAtMs` INTEGER NOT NULL, " +
                        "PRIMARY KEY(`stage`, `occurrenceId`))",
                )
            }
        }

        /** #1642: adds `secondCopy` to `pending_scans` for Dual Messenger / Dual Apps clone profile captures. */
        val MIGRATION_6_7: Migration = object : Migration(6, 7) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE `pending_scans` ADD COLUMN `secondCopy` INTEGER NOT NULL DEFAULT 0")
            }
        }

        /** #1708: adds nullable `direction` ("inbound" | "outbound" | null) to `pending_scans`. */
        val MIGRATION_7_8: Migration = object : Migration(7, 8) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE `pending_scans` ADD COLUMN `direction` TEXT")
            }
        }

        /** adds nullable `scanScope` to isolate queued scans per pairing; pre-v9 rows stay null (unstamped). */
        val MIGRATION_8_9: Migration = object : Migration(8, 9) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE `pending_scans` ADD COLUMN `scanScope` TEXT")
            }
        }

        /** #1575: adds nullable `senderIsService` boolean (Full SMS address classification) to `pending_scans`. */
        val MIGRATION_9_10: Migration = object : Migration(9, 10) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE `pending_scans` ADD COLUMN `senderIsService` INTEGER")
            }
        }

        /** ADR-0076 (#1981): room for message previews; nothing writes to it yet. There is no version 11 on main. */
        val MIGRATION_10_12: Migration = object : Migration(10, 12) {
            override fun migrate(db: SupportSQLiteDatabase) {
                for (column in listOf("previewToken TEXT", "previewEpoch INTEGER", "messageAt INTEGER", "messageIndex INTEGER")) {
                    db.execSQL("ALTER TABLE `pending_scans` ADD COLUMN $column")
                }
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS `preview_beginnings` (`app` TEXT NOT NULL, `token` TEXT NOT NULL, " +
                        "`epoch` INTEGER NOT NULL, `sinceMs` INTEGER NOT NULL, `lostUpToMs` INTEGER NOT NULL, PRIMARY KEY(`app`))",
                )
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS `preview_times` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, " +
                        "`app` TEXT NOT NULL, `atMs` INTEGER NOT NULL, `notedAtMs` INTEGER NOT NULL)",
                )
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_preview_times_app_atMs` ON `preview_times` (`app`, `atMs`)")
            }
        }

        /**
         * Every waiting row knows its pairing and its settings period, and a chat line its ID for the server (#1603).
         * Rows from before get neither: whose they are cannot be proven, so the uploads delete them.
         */
        val MIGRATION_12_13: Migration = object : Migration(12, 13) {
            override fun migrate(db: SupportSQLiteDatabase) {
                for (table in listOf("pending_pings", "usage_events", "comms_events")) {
                    db.execSQL("ALTER TABLE `$table` ADD COLUMN `scanScope` TEXT")
                    db.execSQL("ALTER TABLE `$table` ADD COLUMN `consentPeriod` TEXT")
                    db.execSQL("ALTER TABLE `$table` ADD COLUMN `planVersion` INTEGER")
                    db.execSQL("ALTER TABLE `$table` ADD COLUMN `readAt` INTEGER")
                }
                db.execSQL("ALTER TABLE `pending_scans` ADD COLUMN `consentPeriod` TEXT")
                db.execSQL("ALTER TABLE `pending_scans` ADD COLUMN `planVersion` INTEGER")
                db.execSQL("ALTER TABLE `pending_scans` ADD COLUMN `eventId` TEXT")
                db.execSQL("ALTER TABLE `pending_scans` ADD COLUMN `maybeReadSince` INTEGER")
                db.execSQL("ALTER TABLE `pending_scans` ADD COLUMN `writtenAt` INTEGER")
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS `pending_searches` (" +
                        "`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `engine` TEXT NOT NULL, `query` TEXT NOT NULL, " +
                        "`readAt` INTEGER NOT NULL, `scanScope` TEXT NOT NULL, `consentPeriod` TEXT, `planVersion` INTEGER, `eventId` TEXT NOT NULL)",
                )
            }
        }
    }
}
