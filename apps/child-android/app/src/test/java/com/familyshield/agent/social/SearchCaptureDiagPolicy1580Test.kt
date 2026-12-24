package com.familyshield.agent.social

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Pure-JVM tests for [SearchCaptureDiagPolicy] (issue #1580).
 *
 * Every test states the mutant that would break it (AGENTS.md §3).
 */
class SearchCaptureDiagPolicy1580Test {

    @Test
    fun `matching root package accepts only exact expected browser package`() {
        // Mutant: accept null or foreign package (IME / SystemUI) -> reads wrong window or burns throttle.
        assertTrue(SearchCaptureDiagPolicy.isMatchingRootPackage("com.android.chrome", "com.android.chrome"))
        assertFalse(SearchCaptureDiagPolicy.isMatchingRootPackage("com.android.chrome", null))
        assertFalse(
            SearchCaptureDiagPolicy.isMatchingRootPackage(
                "com.android.chrome",
                "com.google.android.inputmethod.latin",
            ),
        )
        assertFalse(SearchCaptureDiagPolicy.isMatchingRootPackage("com.android.chrome", "com.android.systemui"))
    }

    @Test
    fun `browser read throttle blocks inside interval and opens on boundary or backwards clock`() {
        // Mutant: drop `nowMs >= lastReadAtMs` -> backwards clock wedges browser search reads permanently.
        assertFalse(SearchCaptureDiagPolicy.shouldThrottleBrowserRead(lastReadAtMs = 0L, nowMs = 750L, intervalMs = 750L))
        assertTrue(SearchCaptureDiagPolicy.shouldThrottleBrowserRead(lastReadAtMs = 1_000L, nowMs = 1_749L, intervalMs = 750L))
        assertFalse(SearchCaptureDiagPolicy.shouldThrottleBrowserRead(lastReadAtMs = 1_000L, nowMs = 1_750L, intervalMs = 750L))
        assertFalse(SearchCaptureDiagPolicy.shouldThrottleBrowserRead(lastReadAtMs = 5_000L, nowMs = 4_000L, intervalMs = 750L))
    }

    @Test
    fun `upload disposition classifies server json flags without logging raw bodies`() {
        // Mutant: ignore `collected:false` or `flagged:true` -> 200 collection-off looks identical to 200 safe.
        assertEquals(
            SearchCaptureDiagPolicy.UploadDisposition.COLLECTION_OFF,
            SearchCaptureDiagPolicy.classifyUploadDisposition(200, """{"flagged":false,"collected":false}"""),
        )
        assertEquals(
            SearchCaptureDiagPolicy.UploadDisposition.SAFE,
            SearchCaptureDiagPolicy.classifyUploadDisposition(200, """{"flagged":false,"severity":"info"}"""),
        )
        assertEquals(
            SearchCaptureDiagPolicy.UploadDisposition.ALERT,
            SearchCaptureDiagPolicy.classifyUploadDisposition(201, """{"flagged":true,"throttled":false,"alertId":"a1"}"""),
        )
        assertEquals(
            SearchCaptureDiagPolicy.UploadDisposition.ALERT_THROTTLED,
            SearchCaptureDiagPolicy.classifyUploadDisposition(201, """{"flagged":true,"throttled":true,"alertId":"a1"}"""),
        )
    }

    @Test
    fun `diagnostic log lines are release-safe and never include query text, urls, or ids`() {
        // Mutant: interpolate raw query or full URL into diagnostic line -> leaks child search words to logcat.
        val captured = SearchCaptureDiagPolicy.formatCaptured(
            engine = "google",
            source = SearchCaptureDiagPolicy.CaptureSource.BROWSER_LISTED,
            rootTier = "event_window",
            fgOverride = true,
        )
        assertEquals(
            "search_stage=captured engine=google source=browser_listed tier=event_window fg_override=true",
            captured,
        )

        val uploaded = SearchCaptureDiagPolicy.formatUploaded(
            engine = "google",
            attempt = 1,
            httpCode = 201,
            disposition = SearchCaptureDiagPolicy.UploadDisposition.ALERT,
        )
        assertEquals("search_stage=uploaded engine=google attempt=1 code=201 disposition=alert", uploaded)

        val refused = SearchCaptureDiagPolicy.formatUploadRefused(engine = "google", httpCode = 401)
        assertEquals("search_stage=upload_refused engine=google code=401", refused)

        val failed = SearchCaptureDiagPolicy.formatUploadFailed(engine = "youtube", attempt = 2, httpCode = 503)
        assertEquals("search_stage=upload_failed engine=youtube attempt=2 code=503", failed)

        val failedIo = SearchCaptureDiagPolicy.formatUploadFailed(
            engine = "youtube",
            attempt = 1,
            httpCode = null,
            errorType = "SocketTimeoutException",
        )
        assertEquals("search_stage=upload_failed engine=youtube attempt=1 error=SocketTimeoutException", failedIo)

        val readErr = SearchCaptureDiagPolicy.formatReadError("IllegalStateException: child-synth-8888")
        assertFalse(readErr.contains("child-synth-8888"))
        assertEquals("search_stage=read_error error=IllegalStateException", readErr)

        val exhausted = SearchCaptureDiagPolicy.formatUploadExhausted(engine = "google", attempts = 4)
        assertEquals("search_stage=upload_exhausted engine=google attempts=4", exhausted)

        val skipped = SearchCaptureDiagPolicy.formatSkipped(
            pkg = "com.android.chrome",
            reason = SearchCaptureDiagPolicy.SkipReason.ROOT_FOREIGN,
            suppressed = 4,
            foreignPkg = "com.miui.home",
        )
        assertEquals("search_stage=skipped reason=root_foreign pkg=com.android.chrome foreign_pkg=com.miui.home suppressed=4", skipped)

        // Sanitiser strips query/URL separators if an unexpected value were ever passed.
        val sanitized = SearchCaptureDiagPolicy.formatCaptured(
            engine = "google?q=secret words",
            source = SearchCaptureDiagPolicy.CaptureSource.BROWSER_LOOKALIKE,
        )
        assertFalse(sanitized.contains("secret"))
        assertFalse(sanitized.contains("?q="))
        assertEquals("search_stage=captured engine=google source=browser_lookalike", sanitized)
    }

    @Test
    fun `skip log throttle rate-limits noisy skips per key and reports suppressed count on next emit`() {
        // Mutant: omit rate-limiting or drop suppressed counter -> logcat floods or hides exact skip volume.
        val throttle = SearchCaptureDiagPolicy.SkipLogThrottle(intervalMs = 60_000L)
        val first = throttle.evaluate("com.android.chrome:root_null", 1_000L)
        assertTrue(first.emit)
        assertEquals(0, first.suppressedSinceLast)

        assertFalse(throttle.evaluate("com.android.chrome:root_null", 5_000L).emit)
        assertFalse(throttle.evaluate("com.android.chrome:root_null", 10_000L).emit)

        // Different reason for the same package logs independently.
        assertTrue(throttle.evaluate("com.android.chrome:bar_focused", 5_000L).emit)

        // Interval elapsed: emits again with suppressedSinceLast = 2.
        val afterWindow = throttle.evaluate("com.android.chrome:root_null", 61_000L)
        assertTrue(afterWindow.emit)
        assertEquals(2, afterWindow.suppressedSinceLast)

        // Backwards clock: never wedges.
        val backwards = throttle.evaluate("com.android.chrome:root_null", 50_000L)
        assertTrue(backwards.emit)
        assertEquals(0, backwards.suppressedSinceLast)
    }
}
