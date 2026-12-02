package com.familyshield.agent.setup

import android.annotation.SuppressLint
import android.content.Context
import android.provider.Settings
import java.security.MessageDigest
import java.util.Locale

/**
 * Issue #1409: stable, non-PII hardware installation fingerprint sent with `POST /v1/devices/pair/claim`.
 *
 * Android's `Settings.Secure.ANDROID_ID` (SSAID) is scoped to `(signing key, physical device, OS user)`,
 * so it survives app uninstall and reinstall while remaining distinct across two physical handsets of
 * the same model. Hashing with a domain-separated prefix produces a 64-char lowercase hex digest without
 * transmitting the raw OS identifier.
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
