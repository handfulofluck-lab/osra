package com.familyshield.agent.update

import java.io.File
import java.time.Instant
import java.util.Base64
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The two public update-file keys of the family build (#586), read from the workflow that puts them into the app, and
 * asked through the app's own check. The signatures were made once with the real private keys on our own PC. What they
 * sign is worthless on a phone: build 1, valid for one day in 2020, and an address that doesn't exist.
 */
class FamilyUpdateKeysTest {
    private val workflow = generateSequence(File("").absoluteFile, File::getParentFile)
        .map { File(it, ".github/workflows/full-release.yml") }.first(File::isFile).readText()

    private fun key(id: String): ByteArray =
        Regex("OSRA_FULL_UPDATE_${id.uppercase()}: ([0-9a-f]{64})\\b").findAll(workflow).single().groupValues[1]
            .chunked(2).map { it.toInt(16).toByte() }.toByteArray()

    private fun check(keyId: String, signature: String, installed: Long = 0, now: String = "2020-01-01T12:00:00Z") =
        FullUpdatePolicy(
            publicKeys = mapOf("m1" to key("m1"), "m2" to key("m2")),
            packageName = "com.osratech.child.full",
            installedVersion = installed,
            sdkVersion = 34,
            now = { Instant.parse(now) },
        ).verifyManifest(manifest(keyId), Base64.getDecoder().decode(signature))

    private fun manifest(keyId: String) = (
        """{"schema":1,"keyId":"$keyId","packageName":"com.osratech.child.full","versionCode":1,""" +
            """"url":"https://osratech.com/android/test-only.apk","sha256":"${"0".repeat(64)}","size":1,"minSdk":26,""" +
            """"releasedAt":"2020-01-01T00:00:00Z","expiresAt":"2020-01-02T00:00:00Z"}"""
        ).toByteArray()

    @Test
    fun `a file signed with either new key is accepted`() {
        assertEquals("m1", check("m1", SIGNED_BY_M1).manifest?.keyId)
        assertEquals("m2", check("m2", SIGNED_BY_M2).manifest?.keyId)
    }

    @Test
    fun `the keys of 12 November and a swapped name are refused`() {
        assertEquals(UpdateRefusal.BAD_SIGNATURE, check("m1", SIGNED_BY_OLD_M1).refusal)
        assertEquals(UpdateRefusal.BAD_SIGNATURE, check("m2", SIGNED_BY_OLD_M2).refusal)
        assertEquals(UpdateRefusal.BAD_SIGNATURE, check("m1", SIGNED_BY_M2).refusal)
    }

    @Test
    fun `these test files are worthless on a real phone`() {
        assertEquals(UpdateRefusal.NOT_NEWER, check("m1", SIGNED_BY_M1, installed = 1).refusal)
        assertEquals(UpdateRefusal.STALE_MANIFEST, check("m1", SIGNED_BY_M1, now = "2026-12-31T00:00:00Z").refusal)
    }

    private companion object {
        const val SIGNED_BY_M1 = "b8ZJEeExasbjAy1FUxyeE+0RAR8SrmG+D1qPTF4CA9BZwGECikXSgseKZ1hFR7sCgILm421MqOAcExbCW4bECQ=="
        const val SIGNED_BY_M2 = "o8aRCTD+Uml0o57y1F0/+1+H32xK2EzM3rim0lR0nV6JUQTXyRSAqD/jVgTYT0WlRSySH404t/vZWnvRhWzfAg=="
        const val SIGNED_BY_OLD_M1 = "5pSAjJpKjiarMVvvQjdMqFlnlEOpB/YaYiM7s+tgks8ys1pO6F1zmt8LSSDcVZi86ZajTdZnzOSCm7jEhONHCw=="
        const val SIGNED_BY_OLD_M2 = "Ilby9gRFE/a/Iy3OJHewPSfzrmSLprIFuejJ3QQRIueuo1IGQ0NiOPjc7A9p7Vx72oh8g+FVzbt+L9xEeKlrDw=="
    }
}
