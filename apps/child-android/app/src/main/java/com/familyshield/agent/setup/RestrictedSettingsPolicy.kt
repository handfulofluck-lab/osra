package com.familyshield.agent.setup

import android.app.AppOpsManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.os.Process
import android.provider.Settings
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import com.familyshield.agent.security.AccessibilityServiceListPolicy
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/**
 * Live OS state of Android 13+'s `OP_ACCESS_RESTRICTED_SETTINGS` (`android:access_restricted_settings`).
 */
enum class RestrictedSettingsState {
    /** Explicitly allowed (`AppOpsManager.MODE_ALLOWED`): adb/store install or parent already unlocked it. */
    ALLOWED,

    /** Explicitly restricted/denied (`MODE_IGNORED`, `MODE_ERRORED`, `MODE_DEFAULT`, or other non-allowed mode). */
    DENIED,

    /** Could not read `OP_ACCESS_RESTRICTED_SETTINGS` from `AppOpsManager` (blocked by ROM or pre-API-33). */
    UNREADABLE,
}

/**
 * Issue #1131 / #1287: Android 13+ (API 33) blocks sideloaded apps from enabling Accessibility until the
 * parent taps the service once (triggering Android's "Restricted setting" dialog) and then opens
 * App info -> "Allow restricted settings".
 *
 * Pure policy for when onboarding shows that guide (skipping it whenever the live OS state is already
 * allowed, or the app came from a store/Play build) and when the Accessibility step is truly done
 * (only when the service is actually **bound**, not merely listed in Settings.Secure).
 */
object RestrictedSettingsPolicy {

    /** Android 13 (Tiramisu, API 33) introduced Restricted Settings for non-store installs. */
    const val MIN_SDK_INT: Int = 33

    /** AOSP AppOp string for "Allow restricted settings" (API 33+). */
    const val OPSTR_ACCESS_RESTRICTED_SETTINGS: String = "android:access_restricted_settings"

    /** AOSP AppOp integer code for `OP_ACCESS_RESTRICTED_SETTINGS` (fallback when string lookup is blocked). */
    const val OP_ACCESS_RESTRICTED_SETTINGS: Int = 119

    const val MODE_ALLOWED: Int = AppOpsManager.MODE_ALLOWED
    const val MODE_IGNORED: Int = AppOpsManager.MODE_IGNORED
    const val MODE_ERRORED: Int = AppOpsManager.MODE_ERRORED
    const val MODE_DEFAULT: Int = AppOpsManager.MODE_DEFAULT

    private const val FSI: Char = '\u2068'
    private const val PDI: Char = '\u2069'

    /** Recognized app stores whose installs Android does not mark as restricted. */
    private val STORE_INSTALLERS: Set<String> = setOf(
        "com.android.vending",
        "com.amazon.venezia",
        "com.sec.android.app.samsungapps",
        "com.huawei.appmarket",
        "com.xiaomi.mipicks",
        "com.xiaomi.market",
        "com.oppo.market",
        "com.heytap.market",
        "com.vivo.appstore",
    )

    fun isStoreInstaller(installerPackageName: String?): Boolean {
        val normalized = installerPackageName?.trim()?.lowercase().orEmpty()
        return normalized.isNotEmpty() && normalized in STORE_INSTALLERS
    }

    /** Pure classifier (JVM-tested) for `AppOpsManager` `OP_ACCESS_RESTRICTED_SETTINGS` modes. */
    fun classifyAccessRestrictedSettings(opMode: Int?): RestrictedSettingsState = when (opMode) {
        null -> RestrictedSettingsState.UNREADABLE
        MODE_ALLOWED -> RestrictedSettingsState.ALLOWED
        else -> RestrictedSettingsState.DENIED
    }

    /**
     * Show the "Allow restricted settings" guide only on Android 13+ non-store Full builds when
     * `OP_ACCESS_RESTRICTED_SETTINGS` is actually denied (or unreadable on a file sideload).
     *
     * Issue #1287 item 2: checks live `accessRestrictedSettingsMode` first so adb installs
     * (`installer=null, packageSource=0, MODE_ALLOWED`) and sideloads where the parent already
     * granted "Allow restricted settings" skip the step automatically. Play flavor installs and
     * store installs (by installer package name or `PACKAGE_SOURCE_STORE`) never see this guide.
     *
     * #1560 review (Kimi Code / Claude): when the AppOp is unreadable and the install source is
     * unspecified/other, the guide is skipped up front (adb installs), but once the child has opened
     * Accessibility settings and come back with the service still not bound
     * ([accessibilityReturnedUngranted]), Android may really be blocking it, so the guide comes back.
     */
    fun requiresGuide(
        sdkInt: Int,
        installerPackageName: String?,
        isPlayBuild: Boolean = false,
        accessRestrictedSettingsMode: Int? = null,
        packageSource: Int? = null,
        accessibilityReturnedUngranted: Boolean = false,
    ): Boolean {
        if (isPlayBuild) return false
        if (sdkInt < MIN_SDK_INT) return false
        if (isStoreInstaller(installerPackageName)) return false
        if (packageSource == PackageInstaller.PACKAGE_SOURCE_STORE) return false
        return when (classifyAccessRestrictedSettings(accessRestrictedSettingsMode)) {
            RestrictedSettingsState.ALLOWED -> false
            RestrictedSettingsState.DENIED -> true
            RestrictedSettingsState.UNREADABLE -> when (packageSource) {
                PackageInstaller.PACKAGE_SOURCE_UNSPECIFIED,
                PackageInstaller.PACKAGE_SOURCE_OTHER -> accessibilityReturnedUngranted
                else -> true
            }
        }
    }

    /**
     * Issue #1131 acceptance #3: the Accessibility step completes only when the service is both
     * listed in `Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES` **and** actively bound in this
     * process ([isServiceRunning], set from `AccessibilityMonitorService.onServiceConnected`).
     */
    fun isAccessibilityBoundAndEnabled(
        enabledServicesSetting: String?,
        packageName: String,
        serviceClassName: String,
        isServiceRunning: Boolean,
    ): Boolean {
        if (!isServiceRunning || enabledServicesSetting.isNullOrBlank()) return false
        return AccessibilityServiceListPolicy.isEnabled(enabledServicesSetting, packageName, serviceClassName)
    }

    /**
     * Wrap the live service label in Unicode FSI...PDI (`\u2068...\u2069`) so English/mixed labels
     * render cleanly inside Arabic RTL sentences (Arabic Language Bureau, #1131 comment 7168407917).
     */
    fun isolateServiceLabel(label: String): String = "$FSI${label.trim()}$PDI"

    /** Reads the installer package name without throwing on older or restricted devices. */
    fun installerPackageName(context: Context): String? = runCatching {
        val pm = context.packageManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            pm.getInstallSourceInfo(context.packageName).installingPackageName
        } else {
            @Suppress("DEPRECATION")
            pm.getInstallerPackageName(context.packageName)
        }
    }.getOrNull()

    /** Reads `InstallSourceInfo.packageSource` on Android 13+ (API 33), or `null` when unavailable. */
    fun installPackageSource(context: Context): Int? = runCatching {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.packageManager.getInstallSourceInfo(context.packageName).packageSource
        } else {
            null
        }
    }.getOrNull()

    /**
     * Reads the live `AppOpsManager` mode for `OP_ACCESS_RESTRICTED_SETTINGS` on Android 13+.
     * Tries the public string API (`unsafeCheckOpNoThrow`) first and falls back to reflective
     * `checkOpNoThrow(int, int, String)` if string lookup is unavailable; returns `null` if blocked.
     */
    fun readAccessRestrictedSettingsMode(context: Context): Int? {
        if (Build.VERSION.SDK_INT < MIN_SDK_INT) return null
        val ops = context.getSystemService(AppOpsManager::class.java) ?: return null
        val uid = Process.myUid()
        val pkg = context.packageName
        val byName = runCatching {
            ops.unsafeCheckOpNoThrow(OPSTR_ACCESS_RESTRICTED_SETTINGS, uid, pkg)
        }.getOrNull()
        if (byName != null) return byName
        return runCatching {
            val method = AppOpsManager::class.java.getMethod(
                "checkOpNoThrow",
                Int::class.javaPrimitiveType,
                Int::class.javaPrimitiveType,
                String::class.java,
            )
            method.invoke(ops, OP_ACCESS_RESTRICTED_SETTINGS, uid, pkg) as? Int
        }.getOrNull()
    }

    /** Opens OSRA's own App info page so the parent can tap ⋮ -> Allow restricted settings. */
    fun appInfoIntent(packageName: String): Intent =
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
}

/**
 * Issue #1131 review: observes [runningState] while the Accessibility onboarding step (or checklist
 * with Accessibility ungranted) is visible in the foreground, so a parent who returns from Settings
 * before Android finishes binding the accessibility service advances automatically the moment the
 * bind arrives instead of stalling on a stale resume snapshot.
 *
 * Stops observing immediately on [stop] (called when the screen changes or the activity pauses).
 */
class AccessibilityBindObserver(
    private val runningState: StateFlow<Boolean>,
    private val isAccessibilityGranted: () -> Boolean,
    private val onBoundWhileVisible: () -> Unit,
) {
    private var observeJob: Job? = null
    private var attachedLifecycle: Lifecycle? = null
    private var lifecycleObserver: LifecycleEventObserver? = null

    val isObserving: Boolean
        get() = observeJob?.isActive == true

    val isArmed: Boolean
        get() = lifecycleObserver != null || isObserving

    /**
     * Arms observation against [lifecycle] so rendering inside `onResume()` (while Android's
     * [Lifecycle.State] is still [Lifecycle.State.STARTED] before `ON_RESUME` dispatches) still
     * starts collecting as soon as `ON_RESUME` arrives, and cancels immediately on `ON_PAUSE` /
     * `ON_STOP` / `ON_DESTROY` or explicit [stop].
     */
    fun arm(scope: CoroutineScope, lifecycle: Lifecycle) {
        stop()
        if (lifecycle.currentState == Lifecycle.State.DESTROYED) return
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_RESUME -> startCollection(scope)
                Lifecycle.Event.ON_PAUSE,
                Lifecycle.Event.ON_STOP,
                Lifecycle.Event.ON_DESTROY -> cancelCollection()
                else -> Unit
            }
        }
        attachedLifecycle = lifecycle
        lifecycleObserver = observer
        lifecycle.addObserver(observer)
        if (lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) && !isObserving && lifecycleObserver === observer) {
            startCollection(scope)
        }
    }

    fun start(scope: CoroutineScope) {
        stop()
        startCollection(scope)
    }

    private fun startCollection(scope: CoroutineScope) {
        cancelCollection()
        if (runningState.value && isAccessibilityGranted()) {
            stop()
            onBoundWhileVisible()
            return
        }
        observeJob = scope.launch {
            runningState.first { running -> running && isAccessibilityGranted() }
            stop()
            onBoundWhileVisible()
        }
    }

    private fun cancelCollection() {
        observeJob?.cancel()
        observeJob = null
    }

    fun stop() {
        cancelCollection()
        val obs = lifecycleObserver
        val lc = attachedLifecycle
        lifecycleObserver = null
        attachedLifecycle = null
        if (obs != null && lc != null) {
            lc.removeObserver(obs)
        }
    }
}
