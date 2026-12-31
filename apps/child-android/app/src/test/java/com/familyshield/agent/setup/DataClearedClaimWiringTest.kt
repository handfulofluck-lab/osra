package com.familyshield.agent.setup

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * osra-security#8 F2 follow-up (Claude's correction): the fail-closed store must surface three ways — the next claim
 * flags `dataCleared` whatever the device-admin tier, the re-pair notice shows on the form, and a pairing whose secure
 * write could not persist fails visibly instead of starting the agent with a token that only lives in memory. The
 * tamper alert still rides the server-signed `dataCleared` claim, never an unsigned local POST (an unpaired phone's
 * `postInternalAlert` would answer 401).
 *
 * **Why source-text rows.** These decisions live inside an `Activity` and a Hilt `@Singleton` that a plain JVM test
 * cannot start (no Robolectric in this module); the pure halves are `SecureStoreOpener`, `SecureStoreWriter` and
 * `NoopSharedPreferences`, which their own suites test. This suite pins that the Android classes are wired to them.
 *
 * Mutants: drop `settings.secureStoreUnreadable()` from the detection → [the detection is the wipe signature]; drop
 * `put("dataCleared", true)` from the claim → [the claim flags the wipe]; make `savePairing` update caches before the
 * persistence check, or call `startAgent()` on a failed save → [a failed secure write starts nothing]; reuse the
 * cleared-data notice for a fresh secure-save failure → [the failure has its own bilingual recovery sentence]; add a
 * `TamperAlertWorker.enqueue` to [com.familyshield.agent.security.SecureStore] → [the fail-closed store raises no
 * unsigned alert].
 */
class DataClearedClaimWiringTest {

    private val pairing = sourceFile("app/src/main/java/com/familyshield/agent/setup/PairingActivity.kt")
    private val secureStore = sourceFile("app/src/main/java/com/familyshield/agent/security/SecureStore.kt")
    private val agentSettings = sourceFile("app/src/main/java/com/familyshield/agent/data/AgentSettings.kt")

    @Test
    fun `the claim flags the wipe so the parent's Allow raises the tamper alert server-side`() {
        val claim = pairing.substringAfter("private suspend fun claim(").substringBefore("private fun userMessage")
        assertTrue(
            "the claim body must carry dataCleared when the wipe is detected; the server turns that into the " +
                "agent_data_cleared tamper alert on Allow",
            claim.contains("if (dataClearedDetected()) put(\"dataCleared\", true)"),
        )
    }

    @Test
    fun `the detection is the wipe signature plus the fail-closed store, so it fires whatever the admin tier`() {
        val detection = pairing.substringAfter("private fun dataClearedDetected(): Boolean =")
            .substringBefore("\n\n")
        assertTrue(
            "a fail-closed store must flag dataCleared on its own, independent of device-admin",
            detection.contains("settings.secureStoreUnreadable()"),
        )
        assertTrue(
            "the original pm-clear signature stays",
            detection.contains("WipeDetector.dataCleared(") &&
                detection.contains("adminActive = deviceAdmin.isAdminActive()") &&
                detection.contains("pinConfigured = pinStore.isConfigured()"),
        )
        // #1289: the setup marker must be what stops a first install reading as a wipe.
        assertTrue(
            "the detection consults this install's setup marker",
            detection.contains("setupAdminGranted = settings.setupAdminGrantedSync()"),
        )
    }

    @Test
    fun `the re-pair notice is the approved English string, shown from the same detection`() {
        assertTrue(
            "the cleared-data form keeps its original notice; a failed fresh save has its own reviewed line",
            pairing.contains("getString(R.string.wipe_detected_notice)"),
        )
        assertTrue(
            "the notice is gated by the same detection, so it shows without device-admin too",
            pairing.contains("if (dataClearedDetected())"),
        )
    }

    @Test
    fun `a failed secure write starts nothing and never caches a pairing`() {
        // The save is the last word of the block that says whether the pairing was saved.
        val asked = pairing.substringAfter("val saved = com.familyshield.agent.security.AlertPairing").substringBefore("pairing to saved")
        assertTrue("saved is what savePairing says", Regex("settings\\.savePairing\\([^)]*\\)\\s*}\\s*$").containsMatchIn(asked))
        val onSuccess = pairing.substringAfter("result.onSuccess { (pairing, saved) ->").substringBefore("}.onFailure")
        val saveIf = onSuccess.indexOf("if (saved) {")
        val start = onSuccess.indexOf("startAgent()")
        assertTrue("the claim result must be gated on the save", saveIf >= 0)
        assertTrue(
            "startAgent() must run only after a successful savePairing, so a no-op write never starts services",
            start > saveIf,
        )
        assertTrue(
            "a failed save has its own recovery notice rather than falsely claiming data was cleared",
            onSuccess.contains("getString(R.string.pairing_secure_store_failed)"),
        )
    }

    @Test
    fun `the setup marker is committed before the render path reads it`() {
        // Hydrogen's #1473 review: an unawaited `store.edit` lost the race against the read that decides the
        // banner, so the false "data was cleared" notice could still appear on a first install.
        val callback = pairing
            .substringAfter("private val deviceAdminLauncher = registerForActivityResult")
            .substringBefore("private fun launchAdminSheet")
        val write = callback.indexOf("settings.markSetupAdminGrantedSync()")
        assertTrue("the admin callback must commit this install's setup marker", write >= 0)
        assertTrue(
            "the marker must be committed before the render path runs",
            callback.substring(write).contains("onPermissionOrActionReturned()"),
        )
        assertFalse(
            "a launched write races the read (Hydrogen, #1473); the marker must be committed synchronously",
            callback.contains("lifecycleScope.launch { settings.markSetupAdminGranted() }"),
        )
        assertTrue(
            "AgentSettings keeps the synchronous variant beside the suspending one",
            agentSettings.contains("fun markSetupAdminGrantedSync()"),
        )
    }

    @Test
    fun `the secure-write failure notice has bilingual resources beside the wipe notice`() {
        listOf("values", "values-ar").forEach { folder ->
            val resources = sourceFile("app/src/main/res/$folder/strings.xml")
            val wipe = resources.indexOf("<string name=\"wipe_detected_notice\"")
            val secureSave = resources.indexOf("<string name=\"pairing_secure_store_failed\"")
            assertTrue("$folder must keep the original wipe notice", wipe >= 0)
            assertTrue("$folder must define the distinct secure-save notice", secureSave > wipe)
            assertFalse(
                "the Bureau asked for the new entry directly under wipe_detected_notice in $folder",
                resources.substring(wipe + 1, secureSave).contains("<string name="),
            )
        }
        val english = sourceFile("app/src/main/res/values/strings.xml")
        assertTrue(
            "the English is the reviewed recovery sentence",
            english.contains(
                "<string name=\"pairing_secure_store_failed\">OSRA could not save the pairing safely on this phone, " +
                    "so it is not protected yet. Restart the phone and pair it again. If this keeps happening, " +
                    "write to support@osratech.com.</string>",
            ),
        )
    }

    @Test
    fun `savePairing permits only the single transition flag before credential confirmation and updates caches last`() {
        assertTrue("savePairing must retry a recovered store", agentSettings.contains("secure.reopenIfUnreadable()"))
        val savePairing = agentSettings.substringAfter("suspend fun savePairing(").substringBefore("\n    }\n")
        val guard = savePairing.indexOf("if (!secureWriter.writePairing(")
        assertTrue("the persistence guard must exist", guard >= 0)

        val beforeGuard = savePairing.substring(0, guard)
        val editOccurrences = Regex("""\bstore\.edit\b""").findAll(beforeGuard).count()
        assertTrue("at most one early store.edit call is permitted under Decision 1A", editOccurrences <= 1)
        val earlyEdits = Regex("""store\.edit\s*\{([^}]*)\}""").findAll(beforeGuard).toList()
        assertEquals("every early store.edit must match a flat single-flag edit", editOccurrences, earlyEdits.size)
        if (earlyEdits.size == 1) {
            val earlyBody = earlyEdits.single().groupValues[1].trim()
            val stripped = earlyBody.lineSequence()
                .filterNot { it.trimStart().startsWith("//") }
                .joinToString("\n")
            assertTrue(
                "the single early store.edit may set only KEY_PAIRING_TRANSITION_PENDING",
                stripped.startsWith("it[KEY_PAIRING_TRANSITION_PENDING]") &&
                    !Regex("""\.(remove|clear)\s*\(""").containsMatchIn(stripped) &&
                    !Regex("""\bit\s*-=""").containsMatchIn(stripped) &&
                    Regex("""\bit\s*\[""").findAll(stripped).count() == 1,
            )
        }
        assertFalse(
            "no destructive DataStore removal is allowed before credential confirmation",
            Regex("""\.remove\s*\(|it\s*-=|\.clear\s*\(""").containsMatchIn(beforeGuard),
        )

        val afterGuard = savePairing.substring(guard)
        val finalEditRel = afterGuard.indexOf("store.edit {")
        val cacheRel = afterGuard.indexOf("tokenCache = deviceJwt")
        assertTrue("the final DataStore commit must come after the credential confirmation guard", finalEditRel > 0)
        assertTrue("in-memory caches must update only after the credential confirmation guard", cacheRel > 0)
        assertTrue("the final DataStore commit must precede cache updates", finalEditRel < cacheRel)
    }

    @Test
    fun `legacy migration keeps the plaintext copy when the secure write fails closed`() {
        val readSecret = agentSettings.substringAfter("private suspend fun readSecret(").substringBefore("\n    }\n")
        val migrate = readSecret.indexOf("secureWriter.migrate(secureKey, legacy)")
        assertTrue("the migration goes through the verified writer", migrate >= 0)
        val earlyReturnAfterMigrate = readSecret.indexOf("?: return null", migrate)
        assertTrue("the verified migration must have its own early return", earlyReturnAfterMigrate >= 0)
        val remove = readSecret.indexOf("it.remove(plainKey)")
        assertTrue(
            "the plaintext copy is removed only after the migration's own early return, not the unrelated read() one",
            remove > earlyReturnAfterMigrate,
        )
    }

    @Test
    fun `the fail-closed store raises no unsigned alert`() {
        assertFalse(
            "SecureStore must not enqueue a TamperAlertWorker: after failing closed the phone is unpaired, so an " +
                "alert it posted would be unsigned and answer 401. The alert is the server-signed dataCleared one.",
            secureStore.contains("TamperAlertWorker"),
        )
    }

    private fun sourceFile(relative: String): String {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (dir != null) {
            val candidate = File(dir, relative)
            if (candidate.isFile) return candidate.readText()
            dir = dir.parentFile
        }
        throw AssertionError("could not find $relative from ${System.getProperty("user.dir")}")
    }
}
