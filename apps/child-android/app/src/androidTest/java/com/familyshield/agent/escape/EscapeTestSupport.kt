package com.familyshield.agent.escape

import android.accessibilityservice.AccessibilityService
import android.app.Activity
import android.app.Application
import android.app.Instrumentation
import android.app.UiAutomation
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityWindowInfo
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.lifecycle.ActivityLifecycleMonitorRegistry
import androidx.test.runner.lifecycle.Stage
import androidx.test.uiautomator.By
import androidx.test.uiautomator.Configurator
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import com.familyshield.agent.R
import com.familyshield.agent.commands.LockActivity
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.enforcement.AndroidPackageFacts
import com.familyshield.agent.enforcement.BedtimeLockOverrideStore
import com.familyshield.agent.enforcement.BlockActivity
import com.familyshield.agent.enforcement.EssentialPackages
import com.familyshield.agent.enforcement.LockEnforcementPolicy
import com.familyshield.agent.enforcement.LockState
import com.familyshield.agent.security.TamperState
import com.familyshield.agent.services.AccessibilityMonitorService
import com.familyshield.agent.setup.AppInfoSharing
import com.familyshield.agent.vpn.VpnState
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import java.io.BufferedReader
import java.io.Closeable
import java.io.InputStreamReader
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.nio.charset.StandardCharsets
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import java.util.regex.Pattern
import org.junit.Assert.assertTrue

/**
 * Shared deterministic helpers for #741 child-escape instrumentation tests.
 *
 * Every wait is event-driven (UiDevice.wait / ActivityLifecycleCallbacks CountDownLatch /
 * AccessibilityMonitorService.runningState StateFlow) — zero Thread.sleep calls.
 */
internal object EscapeTestSupport {

    const val DEFAULT_TIMEOUT_MS: Long = 10_000L

    /** Synthetic valid six-digit code built dynamically (never a real or literal fixture). */
    fun validTestCode(): String = listOf(2, 4, 6, 8, 1, 3).joinToString("")

    /**
     * "Cancel" works after the first second of the SOS countdown (#2599), and then the page counts from 4 or less.
     * Call it right before each tap on "Cancel" that has to count.
     */
    fun awaitSosCancelWorks(device: UiDevice) {
        val app = InstrumentationRegistry.getInstrumentation().targetContext
        val counting = app.getString(R.string.sos_sending, "#")
        val fourOrLess = Pattern.compile(Pattern.quote(counting.substringBefore("#")) + "[1-4]" + Pattern.quote(counting.substringAfter("#")))
        assertTrue("The countdown must go on", device.wait(Until.hasObject(By.pkg(app.packageName).text(fourOrLess)), 3_000L) == true)
    }

    /** Distinct invalid six-digit code that always fails verification against [validTestCode]. */
    fun wrongTestCode(): String = listOf(9, 7, 5, 3, 1, 9).joinToString("")

    /**
     * Configures UiAutomator to keep AccessibilityMonitorService running alongside UiDevice
     * (default UiAutomation flags suppress third-party accessibility services on Android 11+).
     */
    fun configureUiDevice(instrumentation: Instrumentation): UiDevice {
        Configurator.getInstance().uiAutomationFlags =
            UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES
        instrumentation.getUiAutomation(UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
        return UiDevice.getInstance(instrumentation)
    }

    /** Executes an adb-privileged shell command and drains stdout so execution completes synchronously. */
    fun runShell(instrumentation: Instrumentation, command: String): String {
        val automation = instrumentation.getUiAutomation(
            UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES,
        )
        val pfd = automation.executeShellCommand(command)
        return pfd.use { descriptor ->
            BufferedReader(InputStreamReader(android.os.ParcelFileDescriptor.AutoCloseInputStream(descriptor)))
                .use { reader -> reader.readText() }
        }
    }

    /**
     * AB01 E03 (14 Dec): on the hosted emulator a window from the `android` package sometimes covers the
     * clock app the test opens first (`currentPkg=android`). On a freshly booted, loaded emulator that is
     * usually an "isn't responding" dialog for a system process, which is the environment, not OSRA. Press
     * its "Wait" button (`android:id/aerr_wait`) if one is showing and say what was there, so the test
     * reports the dialog instead of a bare timeout. Returns null when no such dialog was found.
     */
    fun dismissSystemNotRespondingDialog(device: UiDevice): String? {
        val wait = device.findObject(androidx.test.uiautomator.By.res("android", "aerr_wait")) ?: return null
        val title = runCatching {
            device.findObject(androidx.test.uiautomator.By.res("android", "alertTitle"))?.text
        }.getOrNull()
        runCatching { wait.click() }
        device.waitForIdle()
        return title ?: "system not-responding dialog"
    }

    /**
     * Home from any thread. Plain `instrumentation.uiAutomation` must not be used for it: its default flags make
     * Android switch our accessibility service off in the middle of the test.
     */
    fun pressHomeNow(instrumentation: Instrumentation): Boolean = instrumentation
        .getUiAutomation(UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
        .performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)

    /** Type and package of the active window, for a failure message (osra-security#186). Never its text or title. */
    fun frontWindowKind(instrumentation: Instrumentation): String = runCatching {
        val front = instrumentation.getUiAutomation(UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES)
            .windows.firstOrNull { it.isActive } ?: return@runCatching "none"
        val type = when (front.type) {
            AccessibilityWindowInfo.TYPE_APPLICATION -> "application"
            AccessibilityWindowInfo.TYPE_SYSTEM -> "system"
            AccessibilityWindowInfo.TYPE_ACCESSIBILITY_OVERLAY -> "overlay"
            else -> "other"
        }
        "$type/${front.root?.packageName ?: "unreadable"}"
    }.getOrDefault("unavailable")

    /** `mCurrentFocus` and `mFocusedApp` from `dumpsys window`, for failure messages; never throws. */
    fun focusSummary(instrumentation: Instrumentation): String = runCatching {
        runShell(instrumentation, "dumpsys window displays")
            .lineSequence()
            .filter { it.contains("mCurrentFocus") || it.contains("mFocusedApp") }
            .map { it.trim() }
            .take(4)
            .joinToString(" | ")
            .let { if ("mCurrentFocus=null" in it) "$it | ${allWindows(instrumentation)}" else it }
    }.getOrDefault("unavailable")

    /** No window has the focus: what there is, from top to bottom, and the activity on top. */
    private fun allWindows(instrumentation: Instrumentation): String {
        val windows = runShell(instrumentation, "dumpsys window windows").lineSequence().filter { "Window #" in it }
        val top = runShell(instrumentation, "dumpsys activity activities").lineSequence().filter { "topResumedActivity" in it }
        return (windows + top).map { it.trim() }.joinToString(" | ")
    }

    /**
     * Grants SYSTEM_ALERT_WINDOW, enables Location (so LocationOffBlockActivity never intercepts),
     * enables AccessibilityMonitorService, wakes/unlocks the emulator screen, and waits on
     * AccessibilityMonitorService.runningState until onServiceConnected runs.
     */
    fun ensureAccessibilityMonitorBound(instrumentation: Instrumentation, targetContext: Context) {
        val pkg = targetContext.packageName
        val serviceComponent = "$pkg/${AccessibilityMonitorService::class.java.name}"
        runShell(instrumentation, "appops set $pkg SYSTEM_ALERT_WINDOW allow")
        runShell(instrumentation, "settings put secure location_mode 3")
        runShell(instrumentation, "wm dismiss-keyguard")
        runShell(instrumentation, "input keyevent KEYCODE_WAKEUP")
        runShell(instrumentation, "settings put secure enabled_accessibility_services $serviceComponent")
        runShell(instrumentation, "settings put secure accessibility_enabled 1")

        runBlocking {
            withTimeout(DEFAULT_TIMEOUT_MS) {
                AccessibilityMonitorService.runningState.first { it }
            }
        }
    }

    /** The state in which parent settings offers the accessibility settings. The caller binds the service again. */
    fun turnAccessibilityMonitorOff(instrumentation: Instrumentation) {
        runShell(instrumentation, "settings delete secure enabled_accessibility_services")
        runBlocking {
            withTimeout(DEFAULT_TIMEOUT_MS) {
                AccessibilityMonitorService.runningState.first { !it }
            }
        }
    }

    /** Seeds the parent code in the real Hilt-managed ParentPinStore (which also clears attempt debt). */
    fun seedParentCode(targetContext: Context, code: String = validTestCode()) {
        val app = targetContext.applicationContext
        val store = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java).parentPinStore()
        store.set(code)
        // #442: a finished setup has this answer; without it the disclosure would open over the screen under test.
        AppInfoSharing.agree(app, minutesToday = 0)
        TamperState.grantGrace(app, 0L)
    }

    /** Clears the parent code, persisted wrong-try debt, and grace window. */
    fun clearParentCodeAndGrace(targetContext: Context) {
        val app = targetContext.applicationContext
        val store = EntryPointAccessors.fromApplication(app, WorkerEntryPoint::class.java).parentPinStore()
        store.clear()
        TamperState.grantGrace(app, 0L)
    }

    /** Clears LockState and dismisses LockActivity if it is currently showing. */
    fun clearLockAndDismiss(targetContext: Context) {
        val app = targetContext.applicationContext
        LockState.clear(app)
        if (LockActivity.isShowing) {
            app.startActivity(
                Intent(app, LockActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(LockActivity.EXTRA_MODE, LockActivity.MODE_UNLOCK),
            )
        }
    }

    /**
     * #2453 (8148193115): clears residual block state left over from a prior instrumentation row
     * (paused-internet flag, bedtime override, VPN filter-loss state, and any live BlockActivity
     * task) so tests that block nothing start from a clean phone.
     */
    fun clearBlockAndDismiss(
        instrumentation: Instrumentation,
        targetContext: Context,
        entry: WorkerEntryPoint,
    ) {
        val app = targetContext.applicationContext
        runCatching { entry.ruleRepository().setPausedInternet(false) }
        runCatching { BedtimeLockOverrideStore.clear(app) }
        runCatching { VpnState.clearFilterLoss(app) }
        val stages = listOf(
            Stage.PRE_ON_CREATE,
            Stage.CREATED,
            Stage.STARTED,
            Stage.RESUMED,
            Stage.PAUSED,
            Stage.STOPPED,
        )
        runCatching {
            instrumentation.runOnMainSync {
                val monitor = ActivityLifecycleMonitorRegistry.getInstance()
                val openBlocks = stages
                    .flatMap { stage -> monitor.getActivitiesInStage(stage) }
                    .filterIsInstance<BlockActivity>()
                    .distinct()
                for (block in openBlocks) {
                    if (!block.isFinishing && !block.isDestroyed) {
                        runCatching { block.finishAndRemoveTask() }.onFailure { block.finish() }
                    }
                }
            }
        }
        runCatching {
            val taskIdRegex = Regex("""Task\{\S+ #(\d+) """)
            runShell(instrumentation, "dumpsys activity recents")
                .lineSequence()
                .filter { "* Recent #" in it && "BlockActivity" in it }
                .mapNotNull { taskIdRegex.find(it)?.groupValues?.get(1) }
                .forEach { taskId -> runShell(instrumentation, "am stack remove $taskId") }
        }
    }

    data class TargetAppIntent(
        val packageName: String,
        val label: String,
        val intent: Intent,
    )

    private fun isEligibleNonEssentialApp(context: Context, packageName: String): Boolean {
        if (packageName.isBlank() || packageName == context.packageName) return false
        val facts = AndroidPackageFacts(context)
        if (EssentialPackages.isEssential(packageName, facts)) return false
        if (LockEnforcementPolicy.isExemptPackage(packageName, facts)) return false
        if (LockEnforcementPolicy.isLockAllowlistDenied(packageName, facts.homePackages())) return false
        return true
    }

    private fun appLabelOf(pm: PackageManager, packageName: String): String =
        runCatching {
            pm.getApplicationLabel(pm.getApplicationInfo(packageName, 0)).toString()
        }.getOrDefault(packageName)

    /**
     * Resolves a real installed non-essential launchable app on the emulator for Lock/Block
     * escape rows, preferring standard preinstalled AOSP/Google apps.
     */
    fun findNonEssentialLaunchableApp(context: Context): TargetAppIntent {
        val pm = context.packageManager
        val preferred = listOf(
            "com.google.android.deskclock",
            "com.google.android.calculator",
            "com.android.calculator2",
            "com.google.android.calendar",
            "com.google.android.contacts",
            "com.android.contacts",
            "com.android.chrome",
            "com.google.android.apps.messaging",
        )
        for (pkg in preferred) {
            if (!isEligibleNonEssentialApp(context, pkg)) continue
            val launch = pm.getLaunchIntentForPackage(pkg) ?: continue
            launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
            return TargetAppIntent(pkg, appLabelOf(pm, pkg), launch)
        }
        val query = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val candidates = pm.queryIntentActivities(query, 0)
        for (ri in candidates) {
            val pkg = ri.activityInfo?.packageName ?: continue
            if (!isEligibleNonEssentialApp(context, pkg)) continue
            val launch = pm.getLaunchIntentForPackage(pkg) ?: continue
            launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
            return TargetAppIntent(pkg, appLabelOf(pm, pkg), launch)
        }
        throw AssertionError("No eligible non-essential launchable app found on emulator")
    }

    /** Resolves a real installed non-essential app that handles an ACTION_VIEW deep link. */
    fun findDeepLinkTarget(context: Context): TargetAppIntent {
        val pm = context.packageManager
        val probes = listOf(
            Uri.parse("https://example.com"),
            Uri.parse("sms:5550100"),
            Uri.parse("mailto:parent@example.com"),
        )
        for (uri in probes) {
            val viewIntent = Intent(Intent.ACTION_VIEW, uri)
            val resolved = pm.queryIntentActivities(viewIntent, 0)
            for (ri in resolved) {
                val pkg = ri.activityInfo?.packageName ?: continue
                if (!isEligibleNonEssentialApp(context, pkg)) continue
                val explicit = Intent(Intent.ACTION_VIEW, uri)
                    .setComponent(ComponentName(pkg, ri.activityInfo.name))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                return TargetAppIntent(pkg, appLabelOf(pm, pkg), explicit)
            }
        }
        throw AssertionError("No eligible non-essential ACTION_VIEW deep-link app found on emulator")
    }

    /** Resolves a real installed non-essential app that accepts ACTION_SEND text/plain shares. */
    fun findShareTarget(context: Context): TargetAppIntent {
        val pm = context.packageManager
        val probe = Intent(Intent.ACTION_SEND).setType("text/plain")
        val resolved = pm.queryIntentActivities(probe, 0)
            .filter { it.activityInfo?.packageName?.let { pkg -> isEligibleNonEssentialApp(context, pkg) } == true }
        val preferredOrder = listOf(
            "com.google.android.gm",
            "com.google.android.apps.docs",
            "com.android.chrome",
            "com.google.android.keep",
            "com.google.android.apps.messaging",
        )
        val sorted = resolved.sortedBy { ri ->
            val idx = preferredOrder.indexOf(ri.activityInfo.packageName)
            if (idx >= 0) idx else preferredOrder.size
        }
        val chosen = sorted.firstOrNull()
            ?: throw AssertionError("No eligible non-essential ACTION_SEND share target found on emulator")
        val pkg = chosen.activityInfo.packageName
        val shareIntent = Intent(Intent.ACTION_SEND)
            .setType("text/plain")
            .putExtra(Intent.EXTRA_TEXT, "osra-escape-share-test")
            .setComponent(ComponentName(pkg, chosen.activityInfo.name))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return TargetAppIntent(pkg, appLabelOf(pm, pkg), shareIntent)
    }

    /**
     * Runs [trigger] and blocks on a CountDownLatch until an Activity of type [activityClass]
     * reaches onActivityResumed. Returns the resumed Activity instance or throws AssertionError.
     */
    fun <T : Activity> awaitActivityResumed(
        app: Application,
        activityClass: Class<T>,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
        trigger: () -> Unit,
    ): T {
        val latch = CountDownLatch(1)
        val captured = AtomicReference<T?>(null)
        val callbacks = object : SimpleActivityLifecycleCallbacks() {
            override fun onActivityResumed(activity: Activity) {
                if (activityClass.isInstance(activity)) {
                    captured.set(activityClass.cast(activity))
                    latch.countDown()
                }
            }
        }
        app.registerActivityLifecycleCallbacks(callbacks)
        return try {
            trigger()
            val resumed = latch.await(timeoutMs, TimeUnit.MILLISECONDS)
            val result = captured.get()
            if (!resumed || result == null) {
                throw AssertionError(
                    "Timed out after ${timeoutMs}ms waiting for ${activityClass.simpleName} to resume",
                )
            }
            result
        } finally {
            app.unregisterActivityLifecycleCallbacks(callbacks)
        }
    }

    /**
     * Runs [trigger] and blocks on a CountDownLatch until an Activity of type [activityClass]
     * reaches onActivityDestroyed. Throws AssertionError on timeout.
     */
    fun <T : Activity> awaitActivityDestroyed(
        app: Application,
        activityClass: Class<T>,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
        trigger: () -> Unit,
    ) {
        val latch = CountDownLatch(1)
        val callbacks = object : SimpleActivityLifecycleCallbacks() {
            override fun onActivityDestroyed(activity: Activity) {
                if (activityClass.isInstance(activity)) {
                    latch.countDown()
                }
            }
        }
        app.registerActivityLifecycleCallbacks(callbacks)
        try {
            trigger()
            if (!latch.await(timeoutMs, TimeUnit.MILLISECONDS)) {
                throw AssertionError(
                    "Timed out after ${timeoutMs}ms waiting for ${activityClass.simpleName} to be destroyed",
                )
            }
        } finally {
            app.unregisterActivityLifecycleCallbacks(callbacks)
        }
    }

    /** Collects all views of type [viewClass] in pre-order traversal of [root]. */
    fun <T : View> findViews(root: View, viewClass: Class<T>): List<T> {
        val out = mutableListOf<T>()
        fun walk(v: View) {
            if (viewClass.isInstance(v)) out.add(viewClass.cast(v)!!)
            if (v is ViewGroup) {
                for (i in 0 until v.childCount) walk(v.getChildAt(i))
            }
        }
        walk(root)
        return out
    }
}

/**
 * Minimal loopback HTTP server on 127.0.0.1 for feeding real RuleSetDto JSON into
 * RuleRepository.refresh() through DynamicBaseUrlInterceptor + Moshi + DataStore (zero production
 * test seams and zero external test dependencies).
 */
internal class LocalRulesServer(port: Int = 0) : Closeable {
    private val socket = ServerSocket().apply {
        reuseAddress = true
        bind(InetSocketAddress(InetAddress.getByName("127.0.0.1"), port), 16)
    }
    private val running = AtomicBoolean(true)

    @Volatile
    var rulesJsonBody: String =
        """{"id":"rules-741","rulesVersion":1,"childId":"test-child-741",""" +
            """"screenTime":{"bedtimeStart":"00:00","bedtimeEnd":"00:00"},"appRules":[]}"""

    /** When set, the signed-in reads of the rules and commands get this status and body instead of their own answer. */
    @Volatile
    var refusal: Pair<Int, String>? = null

    /** When true, the server closes the connection without an answer, as a phone without a working network sees it. */
    @Volatile
    var silent: Boolean = false

    val alertPostCount: AtomicInteger = AtomicInteger(0)
    val alertBodies: MutableList<String> = CopyOnWriteArrayList()

    /** Handed out once, to whichever poll comes first. */
    val commands: ConcurrentLinkedQueue<String> = ConcurrentLinkedQueue()

    /** The request line and body of every command ack. */
    val acks: MutableList<String> = CopyOnWriteArrayList()

    /** How long an alert is on its way before it counts as arrived. */
    @Volatile
    var alertDelayMs: Long = 0L

    /** No network for alerts: the connection ends without an answer, and nothing arrives. */
    @Volatile
    var alertsOffline: Boolean = false

    /** Every SOS as it reaches the server, with the elapsed-realtime clock at its first line. */
    val sosPosts = java.util.concurrent.LinkedBlockingQueue<SosPost>()

    /** The first line of every POST, in order. */
    val posts = java.util.concurrent.CopyOnWriteArrayList<String>()

    /** The body of every pairing request. The parent's Allow follows at once. */
    val pairingBodies = java.util.concurrent.CopyOnWriteArrayList<String>()

    /** The body of every telemetry report. */
    val telemetryBodies = java.util.concurrent.CopyOnWriteArrayList<String>()

    val baseUrl: String
        get() = "http://127.0.0.1:${socket.localPort}/"

    private val thread = Thread {
        while (running.get()) {
            val client = runCatching { socket.accept() }.getOrNull() ?: break
            runCatching {
                client.use { conn ->
                    conn.soTimeout = 5_000
                    val reader = BufferedReader(InputStreamReader(conn.getInputStream(), StandardCharsets.UTF_8))
                    val requestLine = reader.readLine() ?: return@use
                    val receivedAtMs = SystemClock.elapsedRealtime()
                    var contentLength = 0
                    while (true) {
                        val header = reader.readLine() ?: break
                        if (header.isEmpty()) break
                        if (header.startsWith("Content-Length:", ignoreCase = true)) {
                            contentLength = header.substringAfter(':').trim().toIntOrNull() ?: 0
                        }
                    }
                    var posted = ""
                    if (contentLength > 0) {
                        val buf = CharArray(contentLength)
                        var read = 0
                        while (read < contentLength) {
                            val n = reader.read(buf, read, contentLength - read)
                            if (n <= 0) break
                            read += n
                        }
                        posted = String(buf, 0, read)
                    }
                    if (requestLine.startsWith("POST")) posts.add(requestLine)
                    if (requestLine.startsWith("POST /v1/alerts/internal ") && posted.contains(""""category":"sos"""")) {
                        sosPosts.add(SosPost(receivedAtMs, posted))
                    }
                    if (requestLine.contains("/telemetry")) telemetryBodies.add(posted)
                    val claim = requestLine.contains("/v1/devices/pair/claim ")
                    val poll = requestLine.contains("/v1/devices/pair/claims/$PAIRING_CLAIM_ID/poll")
                    if (claim) pairingBodies.add(posted)
                    if (requestLine.contains("/v1/alerts")) {
                        if (alertsOffline) return@use
                        if (alertDelayMs > 0L) Thread.sleep(alertDelayMs)
                        alertBodies.add(posted)
                        alertPostCount.incrementAndGet()
                    }
                    if (requestLine.contains("/ack ")) acks.add("$requestLine $posted")
                    if (silent) return@use
                    val isRead = requestLine.startsWith("GET") &&
                        (requestLine.contains("/v1/rules/") || requestLine.contains("/commands"))
                    val refused = refusal?.takeIf { isRead }
                    val body = when {
                        refused != null -> refused.second
                        claim -> """{"claimId":"$PAIRING_CLAIM_ID","pollSecret":"test-poll-secret"}"""
                        poll -> """{"token":"test-jwt-paired","device":{"id":"$PAIRED_DEVICE_ID"},"childId":"test-child-paired","hmacSecret":"test-hmac"}"""
                        requestLine.contains("/v1/rules/") -> rulesJsonBody
                        requestLine.contains("/commands?") -> "[${commands.poll().orEmpty()}]"
                        isRead -> "[]"
                        else -> """{"ok":true}"""
                    }
                    val status = when {
                        refused != null -> "${refused.first} Test"
                        claim -> "202 Accepted"
                        poll -> "201 Created"
                        else -> "200 OK"
                    }
                    val bodyBytes = body.toByteArray(StandardCharsets.UTF_8)
                    val response = buildString {
                        append("HTTP/1.1 $status\r\n")
                        append("Content-Type: application/json\r\n")
                        append("Content-Length: ${bodyBytes.size}\r\n")
                        append("Connection: close\r\n\r\n")
                    }
                    val out = conn.getOutputStream()
                    out.write(response.toByteArray(StandardCharsets.UTF_8))
                    out.write(bodyBytes)
                    out.flush()
                }
            }
        }
    }.apply {
        name = "LocalRulesServer-741"
        isDaemon = true
        start()
    }

    override fun close() {
        running.set(false)
        runCatching { socket.close() }
        runCatching { thread.join(2_000L) }
    }

    class SosPost(val receivedAtMs: Long, val body: String)

    companion object {
        const val PAIRING_CLAIM_ID = "claim-442"
        const val PAIRED_DEVICE_ID = "test-device-paired"
    }
}

internal open class SimpleActivityLifecycleCallbacks : Application.ActivityLifecycleCallbacks {
    override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
    override fun onActivityStarted(activity: Activity) = Unit
    override fun onActivityResumed(activity: Activity) = Unit
    override fun onActivityPaused(activity: Activity) = Unit
    override fun onActivityStopped(activity: Activity) = Unit
    override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
    override fun onActivityDestroyed(activity: Activity) = Unit
}
