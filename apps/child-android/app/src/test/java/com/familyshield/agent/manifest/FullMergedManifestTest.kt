package com.familyshield.agent.manifest

import com.familyshield.agent.security.GuardianAdminReceiver
import com.familyshield.agent.services.AccessibilityMonitorService
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * ADR-0021's merged-manifest gate, **Full half**. The same merge is read as the Play half reads it, but
 * the assertions run the other way: the sideloaded build must keep the capture permissions, the
 * notification listener and the monitoring declaration, because moving a capability to `src/full` is
 * only safe while Full still has it. A flavour split that fails here is a lost feature, not a Play risk.
 */
class FullMergedManifestTest {

    private val artifact: File? by lazy { MergedManifestLocator.locate("full") }
    private val merged: MergedManifest by lazy { MergedManifest.read(artifact!!) }
    private val releaseArtifact: File? by lazy { MergedManifestLocator.locate("full", "Release") }
    private val releaseMerged: MergedManifest by lazy { MergedManifest.read(releaseArtifact!!) }

    @Before
    fun theMergedManifestMustExist() {
        MergedManifestLocator.require(artifact, "full")
        MergedManifestLocator.require(releaseArtifact, "full", "Release")
        println("merged-manifest gate (full debug): ${artifact!!.absolutePath}")
        println("merged-manifest gate (full release): ${releaseArtifact!!.absolutePath}")
    }

    @Test
    fun `full merged manifest declares exactly the reviewed permission allow-list`() {
        for ((buildType, manifest) in listOf("debug" to merged, "release" to releaseMerged)) {
            val violations = FullManifestPolicy.permissionViolations(manifest)
            assertTrue(
                "the Full $buildType artefact's merged permission set changed — review any addition or " +
                    "removal before changing FullManifestPolicy.ALLOWED_PERMISSIONS (osra#631):\n" +
                    violations.joinToString("\n"),
                violations.isEmpty(),
            )
        }
    }

    @Test
    fun `full merged manifest keeps the capture permissions and the listener service`() {
        val expectedPermissions = listOf(
            "android.permission.READ_CALL_LOG",
            "android.permission.READ_SMS",
            "android.permission.BIND_NOTIFICATION_LISTENER_SERVICE",
            "android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS",
        )
        val problems = mutableListOf<String>()
        expectedPermissions.filterNot { it in merged.includedPermissions }
            .forEach { problems += "missing permission $it (ADR-0021 decision 2 / ADR-0016 §4)" }

        val listener = merged.components.firstOrNull { it.name.endsWith("NotificationCaptureService") }
        if (listener == null) {
            problems += "no NotificationCaptureService component — the Full build would capture no notifications"
        } else {
            if ("android.service.notification.NotificationListenerService" !in listener.intentActions) {
                problems += "NotificationCaptureService has no android.service.notification.NotificationListenerService intent filter"
            }
            if (listener.permission != "android.permission.BIND_NOTIFICATION_LISTENER_SERVICE") {
                problems += "NotificationCaptureService must require BIND_NOTIFICATION_LISTENER_SERVICE, " +
                    "found ${listener.permission ?: "no android:permission"}"
            }
        }
        assertTrue(
            "the Full artefact lost a capability the flavor split was supposed to keep:\n" +
                problems.joinToString("\n"),
            problems.isEmpty(),
        )
    }

    @Test
    fun `the Full updater has platform grants and a private result receiver`() {
        for (manifest in listOf(merged, releaseMerged)) {
            // Moving a permission or the receiver out of the Full manifest breaks this check.
            assertTrue("android.permission.REQUEST_INSTALL_PACKAGES" in manifest.includedPermissions)
            assertTrue("android.permission.UPDATE_PACKAGES_WITHOUT_USER_ACTION" in manifest.includedPermissions)
            val receiver = manifest.components.single { it.name.endsWith("FullUpdater\$ResultReceiver") }
            assertTrue("the system result receiver must explicitly be private", receiver.exported == "false")
            val guide = manifest.components.single { it.name.endsWith("PlayProtectUpdateGuideActivity") }
            assertTrue("the Play Protect guide activity must explicitly be private", guide.exported == "false")
            val installActivity = manifest.components.single { it.name.endsWith("FullUpdateInstallActivity") }
            assertTrue("the foreground update install activity must explicitly be private", installActivity.exported == "false")
            val fileProvider = manifest.components.single { it.name == "androidx.core.content.FileProvider" }
            assertTrue("the Full update FileProvider must explicitly be private", fileProvider.exported == "false")
        }
    }

    @Test
    fun `full merged manifests have exactly one package replacement receiver`() {
        for ((buildType, manifest) in listOf("debug" to merged, "release" to releaseMerged)) {
            val receivers = manifest.components.filter {
                it.tag == "receiver" && "android.intent.action.MY_PACKAGE_REPLACED" in it.intentActions
            }
            assertEquals(
                "Full $buildType must replace the shared receiver, not register a second tamper alert",
                listOf("com.familyshield.agent.receivers.FullPackageReplacedReceiver"),
                receivers.map { it.name },
            )
        }
    }

    @Test
    fun `full merged manifest looks for the one-tap battery question`() {
        assertTrue(merged.hasQuery("android.settings.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS"))
    }

    @Test
    fun `full merged manifest keeps isMonitoringTool and the required queries`() {
        val violations = PlayManifestPolicy.monitoringViolations(merged) +
            PlayManifestPolicy.queryViolations(merged)
        assertTrue(
            "the Full artefact must carry the same monitoring declaration and package-visibility " +
                "queries as Play " +
                "(ADR-0021 decisions 3 and 5; Play Protect reads the flag on sideloads):\n" +
                violations.joinToString("\n"),
            violations.isEmpty(),
        )
    }

    /**
     * Issue #170: a test runner must be able to **replace** the package without the parent PIN, which
     * Android only permits for a `testOnly` package. A Full debug build is the artefact the test runner
     * installs, so it must be testOnly. Admin removal is the app's PIN gate (#217), not a dpm command.
     */
    @Test
    fun `full debug merged manifest is testOnly so a test runner may replace the package`() {
        assertTrue(
            "android:testOnly is absent from the Full debug merge. A test runner can then not replace " +
                "the package without the parent PIN (issue #170). Declare it in app/src/debug/AndroidManifest.xml.",
            merged.applicationTestOnly == "true",
        )
    }

    /**
     * Issue #170's acceptance: the sideloaded release build keeps the hard admin. `testOnly` would let
     * anyone replace the package without the parent PIN, so it must be absent from `assembleFullRelease`.
     */
    @Test
    fun `full release merged manifest is not testOnly`() {
        assertNull(
            "android:testOnly=${releaseMerged.applicationTestOnly} is declared in the Full RELEASE merged " +
                "manifest. `testOnly` is exactly what lets an APK be replaced without the parent's consent " +
                "(issue #170); it belongs only in app/src/debug/AndroidManifest.xml.",
            releaseMerged.applicationTestOnly,
        )
    }

    /** Roadmap 3.2: CAMERA is a user-facing feature of the sideloaded flavour too. */
    @Test
    fun `full merged manifest keeps the camera permission the QR scanner needs`() {
        assertTrue(
            "android.permission.CAMERA is missing from the Full merged manifest, so the sideloaded " +
                "build cannot scan the parent's pairing QR code (roadmap 3.2).",
            "android.permission.CAMERA" in merged.includedPermissions,
        )
    }

    /**
     * Issue #217: the Full APK is the artefact the hardware rows install, so the label the system sheets
     * show must survive this flavour's merge as well.
     */
    @Test
    fun `full merged manifest labels the application and the accessibility service`() {
        val violations = PlayManifestPolicy.labellingViolations(
            merged,
            accessibilityServiceClass = AccessibilityMonitorService::class.java.name,
        )
        assertTrue(
            "the Full artefact would name the app after its Application class in system sheets " +
                "(issue #217):\n" + violations.joinToString("\n"),
            violations.isEmpty(),
        )
    }

    /**
     * Issue #202: the Full APK is the artefact the hardware rows install, and the installed component
     * name is what Samsung's Knox registry matches. The rename must survive this flavour's merge too.
     */
    @Test
    fun `full merged manifest declares the renamed device-admin receiver`() {
        val violations = PlayManifestPolicy.adminReceiverViolations(
            merged,
            GuardianAdminReceiver.COMPONENT_CLASS,
        )
        assertTrue(
            "the Full artifact's device-admin receiver changed (issue #202):\n" +
                violations.joinToString("\n"),
            violations.isEmpty(),
        )
    }

    /**
     * osra-security#8 F1: nothing of this app is backed up or moved to another phone. Its database holds chat text
     * waiting for upload, location and usage; a restored copy is also half-paired, because the Keystore key behind
     * the encrypted store does not travel. A restored phone re-pairs instead.
     */
    @Test
    fun `full merged manifests turn backup off with rules that exclude everything`() {
        for ((buildType, manifest) in listOf("debug" to merged, "release" to releaseMerged)) {
            assertTrue("Full $buildType: android:allowBackup must be \"false\", was ${manifest.applicationAllowBackup}",
                manifest.applicationAllowBackup == "false")
            assertTrue("Full $buildType: android:dataExtractionRules must name the exclude-all rules",
                manifest.applicationDataExtractionRules == "@xml/data_extraction_rules")
            assertTrue("Full $buildType: android:fullBackupContent must name the exclude-all rules",
                manifest.applicationFullBackupContent == "@xml/backup_rules")
        }
    }
}
