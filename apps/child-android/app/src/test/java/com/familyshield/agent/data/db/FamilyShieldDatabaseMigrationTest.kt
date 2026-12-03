package com.familyshield.agent.data.db

import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mutants killed: removing the column, changing the 4→5 migration, or not registering it in StorageModule. */
class FamilyShieldDatabaseMigrationTest {
    @Test
    fun `pending scan uncertainty has a registered additive migration`() {
        val database = File("src/main/java/com/familyshield/agent/data/db/FamilyShieldDatabase.kt").readText()
        val storage = File("src/main/java/com/familyshield/agent/di/StorageModule.kt").readText()

        assertTrue(database.contains("version = 5"))
        assertTrue(database.contains("val MIGRATION_4_5: Migration = object : Migration(4, 5)"))
        assertTrue(database.contains("ALTER TABLE `pending_scans` ADD COLUMN `contactUncertain` INTEGER NOT NULL DEFAULT 0"))
        assertTrue(storage.contains("FamilyShieldDatabase.MIGRATION_4_5"))
    }
}
