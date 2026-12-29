package com.familyshield.agent.setup

import android.content.pm.PackageInstaller
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import com.familyshield.agent.services.AccessibilityMonitorService
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Issue #1131 / #1287: Android 13+ non-store install "Allow restricted settings" guidance,
 * live `OP_ACCESS_RESTRICTED_SETTINGS` state check, and live-bound Accessibility completion check.
 *
 * Mutants:
 * - Ignore `accessRestrictedSettingsMode == MODE_ALLOWED` in `requiresGuide` -> allowed-state test goes red.
 * - Return false for `MODE_ERRORED` / `MODE_IGNORED` / `MODE_DEFAULT` on sideload -> denied-state test goes red.
 * - Return true for Play Store (`com.android.vending`), `PACKAGE_SOURCE_STORE`, or Play flavor -> store/Play tests go red.
 * - Return true below API 33 -> Android 12 test goes red.
 * - Ignore `isServiceRunning` in `isAccessibilityBoundAndEnabled` -> listed-but-unbound test goes red.
 */
class RestrictedSettingsPolicyTest {

    private val pkg = "com.osratech.child.full"
    private val service = "com.familyshield.agent.services.AccessibilityMonitorService"
    private val enabledList = "$pkg/$service"

    @Test
    fun `sideloaded Full build on Android 13+ shows the restricted settings guide when denied or unreadable file sideload`() {
        // Explicit denied / restricted modes on non-store installs -> show guide.
        assertTrue(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 33,
                installerPackageName = null,
                isPlayBuild = false,
                accessRestrictedSettingsMode = RestrictedSettingsPolicy.MODE_ERRORED,
                packageSource = PackageInstaller.PACKAGE_SOURCE_LOCAL_FILE,
            ),
        )
        assertTrue(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 34,
                installerPackageName = "com.google.android.packageinstaller",
                isPlayBuild = false,
                accessRestrictedSettingsMode = RestrictedSettingsPolicy.MODE_IGNORED,
                packageSource = PackageInstaller.PACKAGE_SOURCE_DOWNLOADED_FILE,
            ),
        )
        assertTrue(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 35,
                installerPackageName = "com.miui.packageinstaller",
                isPlayBuild = false,
                accessRestrictedSettingsMode = RestrictedSettingsPolicy.MODE_DEFAULT,
                packageSource = PackageInstaller.PACKAGE_SOURCE_LOCAL_FILE,
            ),
        )
        // Unreadable AppOps fallback on file sideloads or unknown packageSource -> fail-safe show guide.
        assertTrue(RestrictedSettingsPolicy.requiresGuide(sdkInt = 33, installerPackageName = null, isPlayBuild = false))
        assertTrue(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 35,
                installerPackageName = "com.miui.packageinstaller",
                isPlayBuild = false,
                accessRestrictedSettingsMode = null,
                packageSource = PackageInstaller.PACKAGE_SOURCE_LOCAL_FILE,
            ),
        )
        assertTrue(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 34,
                installerPackageName = "com.google.android.packageinstaller",
                isPlayBuild = false,
                accessRestrictedSettingsMode = null,
                packageSource = PackageInstaller.PACKAGE_SOURCE_DOWNLOADED_FILE,
            ),
        )
    }

    @Test
    fun `already-allowed restricted settings state skips the guide even on non-store Full builds (#1287)`() {
        // adb install (installer=null, packageSource=0, MODE_ALLOWED) -> skip.
        assertFalse(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 35,
                installerPackageName = null,
                isPlayBuild = false,
                accessRestrictedSettingsMode = RestrictedSettingsPolicy.MODE_ALLOWED,
                packageSource = PackageInstaller.PACKAGE_SOURCE_UNSPECIFIED,
            ),
        )
        // Sideloaded APK where parent already toggled "Allow restricted settings" (MODE_ALLOWED) -> skip.
        assertFalse(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 35,
                installerPackageName = "com.miui.packageinstaller",
                isPlayBuild = false,
                accessRestrictedSettingsMode = RestrictedSettingsPolicy.MODE_ALLOWED,
                packageSource = PackageInstaller.PACKAGE_SOURCE_LOCAL_FILE,
            ),
        )
        assertFalse(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 34,
                installerPackageName = "com.google.android.packageinstaller",
                isPlayBuild = false,
                accessRestrictedSettingsMode = RestrictedSettingsPolicy.MODE_ALLOWED,
                packageSource = PackageInstaller.PACKAGE_SOURCE_DOWNLOADED_FILE,
            ),
        )
        // Even if AppOps is unreadable on an adb install (packageSource=0 / OTHER), skip rather than showing a false guide.
        assertFalse(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 35,
                installerPackageName = null,
                isPlayBuild = false,
                accessRestrictedSettingsMode = null,
                packageSource = PackageInstaller.PACKAGE_SOURCE_UNSPECIFIED,
            ),
        )
        assertFalse(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 34,
                installerPackageName = "com.android.shell",
                isPlayBuild = false,
                accessRestrictedSettingsMode = null,
                packageSource = PackageInstaller.PACKAGE_SOURCE_OTHER,
            ),
        )
    }

    @Test
    fun `1560 unreadable op on source 0 or 1 shows the guide after Accessibility returns still blocked`() {
        // First visit: no false guide on an adb-style install with an unreadable AppOp.
        for (source in listOf(PackageInstaller.PACKAGE_SOURCE_UNSPECIFIED, PackageInstaller.PACKAGE_SOURCE_OTHER)) {
            assertFalse(
                RestrictedSettingsPolicy.requiresGuide(
                    sdkInt = 34,
                    installerPackageName = null,
                    isPlayBuild = false,
                    accessRestrictedSettingsMode = null,
                    packageSource = source,
                    accessibilityReturnedUngranted = false,
                ),
            )
            // The child opened Accessibility settings and came back with the service still unbound:
            // Android may be blocking it, so the restricted-settings guide (and App info) must return.
            assertTrue(
                RestrictedSettingsPolicy.requiresGuide(
                    sdkInt = 34,
                    installerPackageName = null,
                    isPlayBuild = false,
                    accessRestrictedSettingsMode = null,
                    packageSource = source,
                    accessibilityReturnedUngranted = true,
                ),
            )
        }
        // A readable ALLOWED op or a store install never brings the guide back.
        assertFalse(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 34,
                installerPackageName = null,
                isPlayBuild = false,
                accessRestrictedSettingsMode = RestrictedSettingsPolicy.MODE_ALLOWED,
                packageSource = PackageInstaller.PACKAGE_SOURCE_UNSPECIFIED,
                accessibilityReturnedUngranted = true,
            ),
        )
        assertFalse(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 34,
                installerPackageName = "com.android.vending",
                isPlayBuild = false,
                accessRestrictedSettingsMode = null,
                packageSource = PackageInstaller.PACKAGE_SOURCE_UNSPECIFIED,
                accessibilityReturnedUngranted = true,
            ),
        )
    }

    @Test
    fun `store installs and Play flavor never show the restricted settings guide`() {
        assertFalse(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 34,
                installerPackageName = "com.android.vending",
                isPlayBuild = false,
                accessRestrictedSettingsMode = RestrictedSettingsPolicy.MODE_ERRORED,
            ),
        )
        assertFalse(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 34,
                installerPackageName = "com.sec.android.app.samsungapps",
                isPlayBuild = false,
                accessRestrictedSettingsMode = RestrictedSettingsPolicy.MODE_ERRORED,
            ),
        )
        assertFalse(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 34,
                installerPackageName = "com.xiaomi.mipicks",
                isPlayBuild = false,
                accessRestrictedSettingsMode = RestrictedSettingsPolicy.MODE_ERRORED,
            ),
        )
        assertFalse(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 35,
                installerPackageName = "com.regional.unknownstore",
                isPlayBuild = false,
                accessRestrictedSettingsMode = RestrictedSettingsPolicy.MODE_ERRORED,
                packageSource = PackageInstaller.PACKAGE_SOURCE_STORE,
            ),
        )
        assertFalse(
            RestrictedSettingsPolicy.requiresGuide(
                sdkInt = 34,
                installerPackageName = null,
                isPlayBuild = true,
                accessRestrictedSettingsMode = RestrictedSettingsPolicy.MODE_ERRORED,
            ),
        )
    }

    @Test
    fun `classifyAccessRestrictedSettings maps allowed, denied, and unreadable modes cleanly`() {
        assertEquals(
            RestrictedSettingsState.ALLOWED,
            RestrictedSettingsPolicy.classifyAccessRestrictedSettings(RestrictedSettingsPolicy.MODE_ALLOWED),
        )
        assertEquals(
            RestrictedSettingsState.DENIED,
            RestrictedSettingsPolicy.classifyAccessRestrictedSettings(RestrictedSettingsPolicy.MODE_ERRORED),
        )
        assertEquals(
            RestrictedSettingsState.DENIED,
            RestrictedSettingsPolicy.classifyAccessRestrictedSettings(RestrictedSettingsPolicy.MODE_IGNORED),
        )
        assertEquals(
            RestrictedSettingsState.DENIED,
            RestrictedSettingsPolicy.classifyAccessRestrictedSettings(RestrictedSettingsPolicy.MODE_DEFAULT),
        )
        assertEquals(
            RestrictedSettingsState.UNREADABLE,
            RestrictedSettingsPolicy.classifyAccessRestrictedSettings(null),
        )
    }

    @Test
    fun `Android 12 and older never show the restricted settings guide`() {
        assertFalse(RestrictedSettingsPolicy.requiresGuide(sdkInt = 32, installerPackageName = null, isPlayBuild = false))
        assertFalse(RestrictedSettingsPolicy.requiresGuide(sdkInt = 31, installerPackageName = "com.miui.packageinstaller", isPlayBuild = false))
    }

    @Test
    fun `accessibility completes only when both listed in Settings and actively bound`() {
        // Listed in Settings.Secure, but service is NOT bound yet -> incomplete.
        assertFalse(
            RestrictedSettingsPolicy.isAccessibilityBoundAndEnabled(
                enabledServicesSetting = enabledList,
                packageName = pkg,
                serviceClassName = service,
                isServiceRunning = false,
            ),
        )
        // Bound flag true, but Settings list missing -> incomplete.
        assertFalse(
            RestrictedSettingsPolicy.isAccessibilityBoundAndEnabled(
                enabledServicesSetting = null,
                packageName = pkg,
                serviceClassName = service,
                isServiceRunning = true,
            ),
        )
        // Both listed and bound -> complete.
        assertTrue(
            RestrictedSettingsPolicy.isAccessibilityBoundAndEnabled(
                enabledServicesSetting = enabledList,
                packageName = pkg,
                serviceClassName = service,
                isServiceRunning = true,
            ),
        )
    }

    @Test
    fun `service label is wrapped in Unicode FSI and PDI for Arabic RTL isolation`() {
        assertEquals("\u2068OSRA accessibility\u2069", RestrictedSettingsPolicy.isolateServiceLabel(" OSRA accessibility "))
    }

    @Test
    fun `GrantChecks and PairingActivity wire the live bound check and App info button`() {
        val root = findAppSrcRoot()
        val grantChecks = File(root, "java/com/familyshield/agent/setup/GrantChecks.kt").readText()
        val activity = File(root, "java/com/familyshield/agent/setup/PairingActivity.kt").readText()
        // Only the Full edition carries these texts (#2100).
        val enStrings = File(root, "../full/res/values/full_setup_strings.xml").readText()
        val arStrings = File(root, "../full/res/values-ar/full_setup_strings.xml").readText()

        assertTrue(grantChecks.contains("RestrictedSettingsPolicy.isAccessibilityBoundAndEnabled"))
        assertTrue(grantChecks.contains("AccessibilityMonitorService.isRunning"))
        assertTrue(grantChecks.contains("RestrictedSettingsPolicy.appInfoIntent"))

        assertTrue(activity.contains("RestrictedSettingsPolicy.requiresGuide"))
        assertTrue(activity.contains("RestrictedSettingsPolicy.readAccessRestrictedSettingsMode"))
        assertTrue(activity.contains("RestrictedSettingsPolicy.installPackageSource"))
        assertTrue(activity.contains("RestrictedSettingsPolicy.isolateServiceLabel"))
        assertTrue(activity.contains("grants.appInfoIntent()"))
        assertTrue(activity.contains("AccessibilityMonitorService.runningState"))
        assertTrue(activity.contains("accessibilityBindObserver.arm(lifecycleScope, lifecycle)"))
        assertTrue(activity.contains("accessibilityBindObserver.stop()"))
        assertTrue(activity.contains("override fun onPause()"))
        assertFalse(activity.contains("lifecycle.currentState.isAtLeast(androidx.lifecycle.Lifecycle.State.RESUMED)"))

        for (key in listOf(
            "restricted_settings_step_1",
            "restricted_settings_open_app_info",
            "restricted_settings_step_2",
            "restricted_settings_step_3",
            "restricted_settings_waiting",
        )) {
            assertTrue("EN strings missing $key", enStrings.contains("name=\"$key\""))
            assertTrue("AR strings missing $key", arStrings.contains("name=\"$key\""))
        }
        // Arabic Bureau #1131 (7168407917): no "top right" direction hardcoding and no Latin "Android".
        assertTrue(arStrings.contains("في أعلى الشاشة"))
        assertTrue(arStrings.contains("السماح بالإعدادات المحظورة"))
    }

    @Test
    fun `return before bind followed by bind while visible advances once and stops observing`() {
        val running = MutableStateFlow(false)
        val scope = CoroutineScope(Dispatchers.Unconfined + Job())
        var advances = 0
        val observer = AccessibilityBindObserver(
            runningState = running,
            isAccessibilityGranted = {
                RestrictedSettingsPolicy.isAccessibilityBoundAndEnabled(
                    enabledServicesSetting = enabledList,
                    packageName = pkg,
                    serviceClassName = service,
                    isServiceRunning = running.value,
                )
            },
            onBoundWhileVisible = { advances += 1 },
        )
        try {
            // Parent returned to PairingActivity before Android finished binding -> still waiting.
            observer.start(scope)
            assertTrue(observer.isObserving)
            assertEquals(0, advances)

            // Android finishes binding while the Accessibility step is still visible -> advances now.
            running.value = true
            assertEquals(1, advances)
            assertFalse(observer.isObserving)

            // Subsequent flips do not re-trigger once stopped.
            running.value = false
            running.value = true
            assertEquals(1, advances)
        } finally {
            observer.stop()
            scope.cancel()
        }
    }

    @Test
    fun `stopping observer when leaving foreground ignores later bind`() {
        val running = MutableStateFlow(false)
        val scope = CoroutineScope(Dispatchers.Unconfined + Job())
        var advances = 0
        val observer = AccessibilityBindObserver(
            runningState = running,
            isAccessibilityGranted = {
                RestrictedSettingsPolicy.isAccessibilityBoundAndEnabled(
                    enabledServicesSetting = enabledList,
                    packageName = pkg,
                    serviceClassName = service,
                    isServiceRunning = running.value,
                )
            },
            onBoundWhileVisible = { advances += 1 },
        )
        try {
            observer.start(scope)
            assertTrue(observer.isObserving)

            // Activity pauses / leaves foreground.
            observer.stop()
            assertFalse(observer.isObserving)

            // Service binds while backgrounded -> observer must not fire.
            running.value = true
            assertEquals(0, advances)
        } finally {
            observer.stop()
            scope.cancel()
        }
    }

    @Test
    fun `bind that arrives before observer subscribes advances immediately without stalling`() {
        val running = MutableStateFlow(true)
        val scope = CoroutineScope(Dispatchers.Unconfined + Job())
        var advances = 0
        val observer = AccessibilityBindObserver(
            runningState = running,
            isAccessibilityGranted = {
                RestrictedSettingsPolicy.isAccessibilityBoundAndEnabled(
                    enabledServicesSetting = enabledList,
                    packageName = pkg,
                    serviceClassName = service,
                    isServiceRunning = running.value,
                )
            },
            onBoundWhileVisible = { advances += 1 },
        )
        try {
            observer.start(scope)
            assertEquals(1, advances)
            assertFalse(observer.isObserving)
        } finally {
            observer.stop()
            scope.cancel()
        }
    }

    @Test
    fun `AccessibilityMonitorService isRunning transitions drive runningState observer`() {
        val previous = AccessibilityMonitorService.isRunning
        val scope = CoroutineScope(Dispatchers.Unconfined + Job())
        var advances = 0
        try {
            AccessibilityMonitorService.isRunning = false
            val observer = AccessibilityBindObserver(
                runningState = AccessibilityMonitorService.runningState,
                isAccessibilityGranted = {
                    RestrictedSettingsPolicy.isAccessibilityBoundAndEnabled(
                        enabledServicesSetting = enabledList,
                        packageName = pkg,
                        serviceClassName = service,
                        isServiceRunning = AccessibilityMonitorService.isRunning,
                    )
                },
                onBoundWhileVisible = { advances += 1 },
            )
            observer.start(scope)
            assertTrue(observer.isObserving)
            assertEquals(0, advances)

            AccessibilityMonitorService.isRunning = true
            assertEquals(1, advances)
            assertFalse(observer.isObserving)
        } finally {
            AccessibilityMonitorService.isRunning = previous
            scope.cancel()
        }
    }

    @Test
    fun `render at STARTED followed by ON_RESUME then late bind advances once and stops observing`() {
        val owner = FakeLifecycleOwner()
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_CREATE)
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)
        assertEquals(Lifecycle.State.STARTED, owner.lifecycle.currentState)

        val running = MutableStateFlow(false)
        val scope = CoroutineScope(Dispatchers.Unconfined + Job())
        var advances = 0
        val observer = AccessibilityBindObserver(
            runningState = running,
            isAccessibilityGranted = {
                RestrictedSettingsPolicy.isAccessibilityBoundAndEnabled(
                    enabledServicesSetting = enabledList,
                    packageName = pkg,
                    serviceClassName = service,
                    isServiceRunning = running.value,
                )
            },
            onBoundWhileVisible = { advances += 1 },
        )
        try {
            // Matches PairingActivity rendering inline inside onResume() before ON_RESUME dispatches.
            observer.arm(scope, owner.lifecycle)
            assertTrue(observer.isArmed)
            assertFalse(observer.isObserving)
            assertEquals(0, advances)

            // Lifecycle reaches RESUMED -> collection starts.
            owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_RESUME)
            assertTrue(observer.isObserving)
            assertEquals(0, advances)

            // Late service bind arrives while visible -> advances once and detaches.
            running.value = true
            assertEquals(1, advances)
            assertFalse(observer.isObserving)
            assertFalse(observer.isArmed)
        } finally {
            observer.stop()
            scope.cancel()
        }
    }

    @Test
    fun `armed observer pauses on ON_PAUSE and ignores bind while backgrounded`() {
        val owner = FakeLifecycleOwner()
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_CREATE)
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)

        val running = MutableStateFlow(false)
        val scope = CoroutineScope(Dispatchers.Unconfined + Job())
        var advances = 0
        val observer = AccessibilityBindObserver(
            runningState = running,
            isAccessibilityGranted = {
                RestrictedSettingsPolicy.isAccessibilityBoundAndEnabled(
                    enabledServicesSetting = enabledList,
                    packageName = pkg,
                    serviceClassName = service,
                    isServiceRunning = running.value,
                )
            },
            onBoundWhileVisible = { advances += 1 },
        )
        try {
            observer.arm(scope, owner.lifecycle)
            owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_RESUME)
            assertTrue(observer.isObserving)

            // Backgrounding cancels collection; a late bind while paused does not fire.
            owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_PAUSE)
            assertFalse(observer.isObserving)
            running.value = true
            assertEquals(0, advances)

            // Screen replacement / explicit stop detaches the lifecycle observer cleanly.
            observer.stop()
            assertFalse(observer.isArmed)
        } finally {
            observer.stop()
            scope.cancel()
        }
    }

    @Test
    fun `already RESUMED and already bound advances once without double firing`() {
        val owner = FakeLifecycleOwner()
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_CREATE)
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_START)
        owner.registry.handleLifecycleEvent(Lifecycle.Event.ON_RESUME)

        val running = MutableStateFlow(true)
        val scope = CoroutineScope(Dispatchers.Unconfined + Job())
        var advances = 0
        val observer = AccessibilityBindObserver(
            runningState = running,
            isAccessibilityGranted = {
                RestrictedSettingsPolicy.isAccessibilityBoundAndEnabled(
                    enabledServicesSetting = enabledList,
                    packageName = pkg,
                    serviceClassName = service,
                    isServiceRunning = running.value,
                )
            },
            onBoundWhileVisible = { advances += 1 },
        )
        try {
            observer.arm(scope, owner.lifecycle)
            assertEquals(1, advances)
            assertFalse(observer.isObserving)
            assertFalse(observer.isArmed)
        } finally {
            observer.stop()
            scope.cancel()
        }
    }

    private class FakeLifecycleOwner : LifecycleOwner {
        val registry: LifecycleRegistry = LifecycleRegistry.createUnsafe(this)
        override val lifecycle: Lifecycle
            get() = registry
    }

    private fun findAppSrcRoot(): File {
        var dir = File(System.getProperty("user.dir") ?: ".")
        repeat(5) {
            val candidate = File(dir, "src/main")
            if (candidate.isDirectory) return candidate
            val nested = File(dir, "app/src/main")
            if (nested.isDirectory) return nested
            dir = dir.parentFile ?: return candidate
        }
        return File("src/main")
    }
}
