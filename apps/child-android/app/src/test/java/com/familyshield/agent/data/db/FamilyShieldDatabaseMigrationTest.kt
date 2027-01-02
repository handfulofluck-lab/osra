package com.familyshield.agent.data.db

import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mutants killed: removing the column/table, changing migrations 4→5 or 5→6, or not registering them in StorageModule. */
class FamilyShieldDatabaseMigrationTest {
    @Test
    fun `pending scan uncertainty and sms harvest occurrences have registered additive migrations`() {
        val database = File("src/main/java/com/familyshield/agent/data/db/FamilyShieldDatabase.kt").readText()
        val storage = File("src/main/java/com/familyshield/agent/di/StorageModule.kt").readText()

        assertTrue(database.contains("version = 13"))
        assertTrue(database.contains("val MIGRATION_4_5: Migration = object : Migration(4, 5)"))
        assertTrue(database.contains("ALTER TABLE `pending_scans` ADD COLUMN `contactUncertain` INTEGER NOT NULL DEFAULT 0"))
        assertTrue(database.contains("val MIGRATION_5_6: Migration = object : Migration(5, 6)"))
        assertTrue(database.contains("CREATE TABLE IF NOT EXISTS `sms_harvest_occurrences`"))
        assertTrue(database.contains("val MIGRATION_6_7: Migration = object : Migration(6, 7)"))
        assertTrue(database.contains("ALTER TABLE `pending_scans` ADD COLUMN `secondCopy` INTEGER NOT NULL DEFAULT 0"))
        assertTrue(database.contains("val MIGRATION_7_8: Migration = object : Migration(7, 8)"))
        assertTrue(database.contains("ALTER TABLE `pending_scans` ADD COLUMN `direction` TEXT"))
        assertTrue(database.contains("val MIGRATION_8_9: Migration = object : Migration(8, 9)"))
        assertTrue(database.contains("ALTER TABLE `pending_scans` ADD COLUMN `scanScope` TEXT"))
        assertTrue(database.contains("val MIGRATION_9_10: Migration = object : Migration(9, 10)"))
        assertTrue(database.contains("ALTER TABLE `pending_scans` ADD COLUMN `senderIsService` INTEGER"))
        assertTrue(storage.contains("FamilyShieldDatabase.MIGRATION_4_5"))
        assertTrue(storage.contains("FamilyShieldDatabase.MIGRATION_5_6"))
        assertTrue(storage.contains("FamilyShieldDatabase.MIGRATION_6_7"))
        assertTrue(storage.contains("FamilyShieldDatabase.MIGRATION_7_8"))
        assertTrue(storage.contains("FamilyShieldDatabase.MIGRATION_8_9"))
        assertTrue(storage.contains("FamilyShieldDatabase.MIGRATION_9_10"))
        assertTrue(storage.contains("FamilyShieldDatabase.MIGRATION_10_12"))
        assertTrue(storage.contains("FamilyShieldDatabase.MIGRATION_12_13"))
    }
}
