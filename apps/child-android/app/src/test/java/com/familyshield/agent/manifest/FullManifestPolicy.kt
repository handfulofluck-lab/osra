package com.familyshield.agent.manifest

/**
 * Closed reviewed permission allow-list for the **Full** (sideloaded) Android child artefact (`osra#631`,
 * ADR-0021 / ADR-0039).
 *
 * Why this exists alongside [PlayManifestPolicy]: `FullMergedManifestTest` previously asserted only that
 * Full's expected permissions were *present*. A new permission brought in by a dependency upgrade or an
 * unreviewed manifest edit would pass silently. Keeping an exact closed allow-list for Full gives the
 * sideloaded build the same fail-closed gate Play already has: any unexpected or missing permission fails
 * `FullMergedManifestTest` on both the debug and release merged manifests until explicitly reviewed here.
 */
object FullManifestPolicy {

    private const val PLAY_DYNAMIC_RECEIVER_PERMISSION =
        "com.osratech.child.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"

    /** Permissions declared only by the Full flavour (and its `com.osratech.child.full` applicationId). */
    val FULL_ONLY_PERMISSIONS: Map<String, String> = linkedMapOf(
        "android.permission.BIND_NOTIFICATION_LISTENER_SERVICE" to
            "src/full — ADR-0016 §4 notification capture (NotificationCaptureService)",
        "android.permission.READ_CALL_LOG" to
            "src/full — ADR-0021 decision 2 call-log capture",
        "android.permission.READ_SMS" to
            "src/full — ADR-0021 decision 2 SMS capture",
        "android.permission.KILL_BACKGROUND_PROCESSES" to
            "src/full — #1183 best-effort background process kill under Lock",
        "android.permission.REQUEST_INSTALL_PACKAGES" to
            "src/full — ADR-0039 D5 Full self-updater",
        "android.permission.UPDATE_PACKAGES_WITHOUT_USER_ACTION" to
            "src/full — ADR-0039 D5 silent Full self-update on Android 12+",
        "android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS" to
            "src/full — #1636 one-tap battery exemption dialog",
        "com.osratech.child.full.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION" to
            "androidx.core — context-registered receivers; declared signature permission of the Full app (ADR-0039 D1)",
    )

    /** Every permission the Full artefact may carry after merging, with where it comes from. */
    val ALLOWED_PERMISSIONS: Map<String, String> = LinkedHashMap<String, String>().apply {
        for ((permission, reason) in PlayManifestPolicy.ALLOWED_PERMISSIONS) {
            if (permission != PLAY_DYNAMIC_RECEIVER_PERMISSION) {
                put(permission, reason)
            }
        }
        putAll(FULL_ONLY_PERMISSIONS)
    }

    /** Unexpected (unreviewed) and missing permissions relative to [ALLOWED_PERMISSIONS]. Empty means exact match. */
    fun permissionViolations(manifest: MergedManifest): List<String> {
        val violations = mutableListOf<String>()
        val actual = manifest.includedPermissions
        for (permission in (actual - ALLOWED_PERMISSIONS.keys).sorted()) {
            violations += "UNREVIEWED $permission — not on FullManifestPolicy.ALLOWED_PERMISSIONS; " +
                "review the permission before adding it to the Full artefact (osra#631)"
        }
        for (permission in (ALLOWED_PERMISSIONS.keys - actual).sorted()) {
            violations += "MISSING $permission — expected on FullManifestPolicy.ALLOWED_PERMISSIONS (${ALLOWED_PERMISSIONS[permission]})"
        }
        return violations
    }
}
