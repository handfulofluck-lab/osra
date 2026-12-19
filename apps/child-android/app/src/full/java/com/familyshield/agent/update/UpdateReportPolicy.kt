package com.familyshield.agent.update

import java.time.Instant

internal object UpdateReportPolicy {
    val CHANNELS = setOf("production", "stable", "test")
    val RESULTS = setOf("up_to_date", "downloaded", "prompted", "installed", "failed")
    val FAILURE_CODES = setOf(
        "bad_signature", "bad_manifest", "stale_manifest", "wrong_package", "wrong_signer",
        "version_mismatch", "bad_url", "bad_hash", "unsupported_sdk", "network", "download",
        "storage", "install_session", "install_denied", "other",
    )

    fun refusalCode(refusal: UpdateRefusal): String? =
        if (refusal == UpdateRefusal.NOT_NEWER) null else refusal.name.lowercase()

    fun shouldReportImmediately(previous: UpdateProgressReport?, next: UpdateProgressReport?): Boolean {
        if (previous == null || next == null) return true
        return previous.channel != next.channel ||
            previous.lastResult != next.lastResult ||
            previous.failureCode != next.failureCode
    }

    fun checkedAt(epochMs: Long): String = Instant.ofEpochMilli(epochMs).toString()
}
