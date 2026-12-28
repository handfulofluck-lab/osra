package com.familyshield.agent.setup

import android.annotation.SuppressLint
import android.content.Context
import android.provider.Settings
import java.security.MessageDigest
import java.util.Locale

/**
 * Issue #1409: stable per-device identifier sent with `POST /v1/devices/pair/claim`.
 *
 * Computed as a domain-separated SHA-256 digest of Android's `Settings.Secure.ANDROID_ID` (SSAID).
 * SSAID is scoped to `(signing key, physical device, OS user)`, so it survives app uninstall and
 * reinstall while remaining distinct across two physical handsets of the same model (and rotates on
 * factory reset or signing-key change). Because the domain prefix is fixed, treat the resulting
 * digest as a stable per-device identifier: never log it and strip it from API responses.
 */
object DeviceInstallationFingerprint {
    private const val DOMAIN_PREFIX = "osra-device-fingerprint-v1:"

    @SuppressLint("HardwareIds")
    fun forContext(context: Context): String? {
        val raw = runCatching {
            Settings.Secure.getString(context.contentResolver, Settings.Secure.ANDROID_ID)
        }.getOrNull()
        return fromAndroidId(raw)
    }

    fun fromAndroidId(androidId: String?): String? {
        val normalized = androidId?.trim()?.lowercase(Locale.US)
        if (normalized.isNullOrEmpty()) return null
        val digest = MessageDigest.getInstance("SHA-256")
            .digest((DOMAIN_PREFIX + normalized).toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(Locale.US, it) }
    }
}
