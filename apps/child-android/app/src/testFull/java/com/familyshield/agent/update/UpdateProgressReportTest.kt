package com.familyshield.agent.update

import android.content.Context
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mockito.Mockito

class UpdateProgressReportTest {

    @Test
    fun `terminal update state survives process recreation as one committed tuple`() {
        val preferences = FakePreferences()
        val state = FullUpdateState(contextWithPreferences(preferences))
        assertNull(state.updateReport())
        assertEquals(
            UpdateRecordResult.WRITTEN,
            state.recordCheckResult(
                channel = "test",
                checkedAtMs = 1_765_400_000_000L,
                result = "downloaded",
                failureCode = null,
            ),
        )

        val reopened = FullUpdateState(contextWithPreferences(preferences)).updateReport()
        assertEquals(
            UpdateProgressReport(
                channel = "test",
                lastCheckAt = "2025-12-10T20:53:20Z",
                lastResult = "downloaded",
                failureCode = null,
            ),
            reopened,
        )
        assertEquals(1, preferences.commitCount)
    }

    @Test
    fun `uncommitted editor mutations are not a published terminal tuple`() {
        val preferences = FakePreferences()
        val editor = preferences.edit()
        editor.putString("update_channel", "test")
        editor.putString("update_last_check_at", "2026-12-12T10:00:00Z")
        editor.putString("update_last_result", "installed")

        assertNull(FullUpdateState(contextWithPreferences(preferences)).updateReport())
        assertEquals(0, preferences.commitCount)
    }

    @Test
    fun `failed terminal commit preserves the previous tuple`() {
        val preferences = FakePreferences()
        val state = FullUpdateState(contextWithPreferences(preferences))
        assertEquals(UpdateRecordResult.WRITTEN, state.recordCheckResult("stable", 1_000L, "up_to_date"))
        val previous = state.updateReport()
        preferences.failCommits = true

        assertEquals(UpdateRecordResult.FAILED, state.recordCheckResult("stable", 2_000L, "downloaded"))
        assertEquals(previous, state.updateReport())
    }

    @Test
    fun `worker downloaded cannot overwrite a later installer outcome`() {
        val state = FullUpdateState(contextWithPreferences(FakePreferences()))
        assertEquals(UpdateRecordResult.WRITTEN, state.recordCheckResult("test", 2_000L, "prompted"))

        assertEquals(
            UpdateRecordResult.SKIPPED,
            state.recordCheckResult("test", 3_000L, "downloaded", onlyIfPreviousBeforeMs = 1_000L),
        )
        assertEquals("prompted", state.updateReport()?.lastResult)
        assertEquals("1970-01-01T00:00:02Z", state.updateReport()?.lastCheckAt)
    }

    @Test
    fun `worker downloaded can replace an outcome from before its check`() {
        val state = FullUpdateState(contextWithPreferences(FakePreferences()))
        assertEquals(UpdateRecordResult.WRITTEN, state.recordCheckResult("test", 1_000L, "prompted"))

        assertEquals(
            UpdateRecordResult.WRITTEN,
            state.recordCheckResult("test", 2_000L, "downloaded", onlyIfPreviousBeforeMs = 1_500L),
        )
        assertEquals("downloaded", state.updateReport()?.lastResult)
    }

    @Test
    fun `immediate report compares outcome not check timestamp`() {
        val previous = UpdateProgressReport("stable", "2026-12-12T10:00:00Z", "failed", "network")
        assertFalse(UpdateReportPolicy.shouldReportImmediately(previous, previous.copy(lastCheckAt = "2026-12-12T10:05:00Z")))
        assertTrue(UpdateReportPolicy.shouldReportImmediately(previous, previous.copy(lastResult = "up_to_date", failureCode = null)))
        assertTrue(UpdateReportPolicy.shouldReportImmediately(previous, previous.copy(failureCode = "other")))
        assertTrue(UpdateReportPolicy.shouldReportImmediately(null, previous))
        assertTrue(UpdateReportPolicy.shouldReportImmediately(previous, previous.copy(channel = "test")))
    }

    @Test
    fun `report vocabularies are exactly the server enums`() {
        assertEquals(setOf("production", "stable", "test"), UpdateReportPolicy.CHANNELS)
        assertEquals(setOf("up_to_date", "downloaded", "prompted", "installed", "failed"), UpdateReportPolicy.RESULTS)
        assertEquals(
            setOf(
                "bad_signature", "bad_manifest", "stale_manifest", "wrong_package", "wrong_signer",
                "version_mismatch", "bad_url", "bad_hash", "unsupported_sdk", "network", "download",
                "storage", "install_session", "install_denied", "other",
            ),
            UpdateReportPolicy.FAILURE_CODES,
        )
        for (refusal in UpdateRefusal.values()) {
            val code = UpdateReportPolicy.refusalCode(refusal)
            if (refusal == UpdateRefusal.NOT_NEWER) {
                assertNull(code)
            } else {
                assertEquals(refusal.name.lowercase(), code)
                assertTrue(requireNotNull(code) in UpdateReportPolicy.FAILURE_CODES)
            }
        }
    }

    @Test
    fun `first upgrade fallback resolves the actual stable or test channel`() {
        assertEquals("production", FullUpdateConfig.channelForBuild(buildChannel = "production"))
        assertEquals("stable", FullUpdateConfig.channelForBuild(buildChannel = "staging", stagingTestApk = "apk"))
        assertEquals(
            "test",
            FullUpdateConfig.channelForBuild(
                useStagingTestChannel = true,
                buildChannel = "staging",
                stagingTestApk = "apk",
            ),
        )
        assertEquals(
            "stable",
            FullUpdateConfig.channelForBuild(
                useStagingTestChannel = true,
                buildChannel = "staging",
                stagingTestApk = "",
            ),
        )
    }

    private fun contextWithPreferences(preferences: FakePreferences): Context {
        val context = Mockito.mock(Context::class.java)
        Mockito.`when`(context.getSharedPreferences("full_update_state", Context.MODE_PRIVATE)).thenReturn(preferences)
        return context
    }
}
