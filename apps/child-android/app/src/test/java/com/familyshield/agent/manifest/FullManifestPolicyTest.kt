package com.familyshield.agent.manifest

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Pins [FullManifestPolicy] itself against synthetic merged-manifest mutants so the Full closed permission
 * allow-list cannot silently weaken into a subset check.
 *
 * Mutants covered:
 * 1. Inject an unreviewed permission (`RECORD_AUDIO` or `QUERY_ALL_PACKAGES`) into a Full merged manifest -> caught.
 * 2. Drop a reviewed Full permission (`READ_SMS` or `REQUEST_INSTALL_PACKAGES`) -> caught.
 * 3. Substitute Play's `com.osratech.child.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION` for Full's -> caught.
 */
class FullManifestPolicyTest {

    private fun merged(
        permissions: Iterable<String> = FullManifestPolicy.ALLOWED_PERMISSIONS.keys,
    ): MergedManifest {
        val uses = permissions.joinToString("\n") { """<uses-permission android:name="$it" />""" }
        return MergedManifest.parse(
            """
            <manifest xmlns:android="http://schemas.android.com/apk/res/android" package="com.familyshield.agent">
                $uses
                <application android:name="com.familyshield.agent.FamilyShieldApp" />
            </manifest>
            """.trimIndent(),
        )
    }

    @Test
    fun `the reviewed Full baseline is clean`() {
        assertEquals(emptyList<String>(), FullManifestPolicy.permissionViolations(merged()))
    }

    @Test
    fun `an unreviewed permission injected by a dependency fails the Full allow-list`() {
        val withAudio = FullManifestPolicy.permissionViolations(
            merged(FullManifestPolicy.ALLOWED_PERMISSIONS.keys + "android.permission.RECORD_AUDIO"),
        )
        assertTrue(withAudio.toString(), withAudio.single().startsWith("UNREVIEWED android.permission.RECORD_AUDIO"))

        val withQueryAll = FullManifestPolicy.permissionViolations(
            merged(FullManifestPolicy.ALLOWED_PERMISSIONS.keys + "android.permission.QUERY_ALL_PACKAGES"),
        )
        assertTrue(
            withQueryAll.toString(),
            withQueryAll.single().startsWith("UNREVIEWED android.permission.QUERY_ALL_PACKAGES"),
        )
    }

    @Test
    fun `a missing reviewed Full permission fails the Full allow-list`() {
        val withoutSms = FullManifestPolicy.permissionViolations(
            merged(FullManifestPolicy.ALLOWED_PERMISSIONS.keys - "android.permission.READ_SMS"),
        )
        assertTrue(withoutSms.toString(), withoutSms.single().startsWith("MISSING android.permission.READ_SMS"))

        val withoutInstall = FullManifestPolicy.permissionViolations(
            merged(FullManifestPolicy.ALLOWED_PERMISSIONS.keys - "android.permission.REQUEST_INSTALL_PACKAGES"),
        )
        assertTrue(
            withoutInstall.toString(),
            withoutInstall.single().startsWith("MISSING android.permission.REQUEST_INSTALL_PACKAGES"),
        )
    }

    @Test
    fun `Play package dynamic-receiver permission is not accepted on Full`() {
        val playDynamic = "com.osratech.child.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"
        val fullDynamic = "com.osratech.child.full.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"
        assertFalse(FullManifestPolicy.ALLOWED_PERMISSIONS.containsKey(playDynamic))
        assertTrue(FullManifestPolicy.ALLOWED_PERMISSIONS.containsKey(fullDynamic))

        val swapped = (FullManifestPolicy.ALLOWED_PERMISSIONS.keys - fullDynamic) + playDynamic
        val violations = FullManifestPolicy.permissionViolations(merged(swapped))
        assertEquals(2, violations.size)
        assertTrue(violations.toString(), violations.any { it.startsWith("UNREVIEWED $playDynamic") })
        assertTrue(violations.toString(), violations.any { it.startsWith("MISSING $fullDynamic") })
    }
}
