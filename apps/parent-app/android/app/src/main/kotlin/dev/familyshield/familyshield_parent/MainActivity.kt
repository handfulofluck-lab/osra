package dev.familyshield.familyshield_parent

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// #742: local_auth needs a FragmentActivity for BiometricPrompt.
class MainActivity : FlutterFragmentActivity() {
    companion object {
        private const val CHANNEL = "dev.familyshield.parent/notifications"
        private const val SHARE_CHANNEL = "dev.familyshield.parent/share"
        private const val SHARE_TIMEOUT_MS = 60_000L
        private const val CHOOSER_BOUND_MS = 120_000L
        private const val POST_NOTIFICATIONS = "android.permission.POST_NOTIFICATIONS"
        private const val REQ_POST_NOTIFICATIONS = 41173
    }

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingShareResult: MethodChannel.Result? = null
    private var chooserLaunched = false
    private var chooserAwaitingPause = false
    private var chooserAwaitingFocus = false
    private var shareTimeout: Runnable? = null
    private var chooserTimeout: Runnable? = null
    private var shareLaunchId = 0
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.familyshield.parent/family_timezone")
            .setMethodCallHandler { call, result ->
                if (call.method == "ianaTimezone") {
                    result.success(java.util.TimeZone.getDefault().id)
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SHARE_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "shareText") {
                    shareText(call.argument<String>("text"), result)
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "areNotificationsEnabled" -> {
                        result.success(
                            NotificationManagerCompat.from(this).areNotificationsEnabled()
                        )
                    }
                    "requestPostNotifications" -> requestPostNotifications(result)
                    "openNotificationSettings" -> openNotificationSettings(result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun requestPostNotifications(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33) {
            result.success(NotificationManagerCompat.from(this).areNotificationsEnabled())
            return
        }
        val granted = ContextCompat.checkSelfPermission(
            this,
            POST_NOTIFICATIONS
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) {
            result.success(NotificationManagerCompat.from(this).areNotificationsEnabled())
            return
        }
        if (pendingPermissionResult != null) {
            result.success(null)
            return
        }
        pendingPermissionResult = result
        ActivityCompat.requestPermissions(
            this,
            arrayOf(POST_NOTIFICATIONS),
            REQ_POST_NOTIFICATIONS
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQ_POST_NOTIFICATIONS) return
        val callback = pendingPermissionResult ?: return
        pendingPermissionResult = null
        if (grantResults.isEmpty()) {
            // Android passes an empty array when the permission dialog is interrupted
            // before the parent answers; report null so Dart does not burn the one-time flag (#1173).
            callback.success(null)
            return
        }
        val granted = grantResults[0] == PackageManager.PERMISSION_GRANTED &&
            NotificationManagerCompat.from(this).areNotificationsEnabled()
        callback.success(granted)
    }

    private fun shareText(text: String?, result: MethodChannel.Result) {
        if (text.isNullOrEmpty()) {
            result.success("failed")
            return
        }
        if (chooserLaunched || pendingShareResult != null) {
            // A timeout settles the Dart call, but the chooser is still in hand until
            // the next return/destroy signal; never stack a second chooser.
            result.success("ambiguous")
            return
        }
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
        }
        // Plain system chooser: Android does not reliably tell us a target was chosen,
        // so a return is reported as ambiguous (never proof of delivery).
        val chooser = Intent.createChooser(send, null)
        pendingShareResult = result
        chooserLaunched = true
        chooserAwaitingPause = false
        chooserAwaitingFocus = false
        val launchId = ++shareLaunchId
        val timeout = Runnable {
            if (shareLaunchId == launchId && pendingShareResult === result) {
                settleShare("ambiguous", chooserDone = false)
            }
        }
        shareTimeout = timeout
        mainHandler.postDelayed(timeout, SHARE_TIMEOUT_MS)
        // Hard bound on the chooser-in-hand flag: even if no lifecycle event ever
        // arrives, the next tap after 120 s may open a chooser again.
        val bound = Runnable {
            if (chooserLaunched && shareLaunchId == launchId) {
                settleShare("ambiguous")
            }
        }
        chooserTimeout = bound
        mainHandler.postDelayed(bound, CHOOSER_BOUND_MS)
        try {
            startActivity(chooser)
        } catch (_: ActivityNotFoundException) {
            settleShare("unavailable")
        } catch (_: Exception) {
            // Includes TransactionTooLargeException and other launch failures.
            settleShare("failed")
        }
    }

    private fun settleShare(outcome: String, chooserDone: Boolean = true) {
        shareTimeout?.let { mainHandler.removeCallbacks(it) }
        shareTimeout = null
        if (chooserDone) {
            chooserTimeout?.let { mainHandler.removeCallbacks(it) }
            chooserTimeout = null
            chooserLaunched = false
            chooserAwaitingPause = false
            chooserAwaitingFocus = false
        }
        val result = pendingShareResult ?: return
        pendingShareResult = null
        try {
            // Exactly one result per request.
            result.success(outcome)
        } catch (_: Exception) {
            // Ignore if the FlutterEngine binary messenger is already torn down.
        }
    }

    private fun onChooserReturned() {
        if (!chooserLaunched) return
        // Return without a reliable chosen signal is neutral: ambiguous, no copy.
        settleShare("ambiguous")
    }

    override fun onPause() {
        super.onPause()
        if (chooserLaunched) chooserAwaitingPause = true
    }

    override fun onResume() {
        super.onResume()
        if (chooserLaunched && chooserAwaitingPause) onChooserReturned()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!chooserLaunched) return
        if (!hasFocus) {
            chooserAwaitingFocus = true
        } else if (chooserAwaitingFocus) {
            onChooserReturned()
        }
    }

    override fun onDestroy() {
        settleShare("ambiguous")
        val callback = pendingPermissionResult
        pendingPermissionResult = null
        if (callback != null) {
            try {
                // Unblock any serialized Dart permission wait if the FlutterEngine
                // outlives this Activity instance (#1173).
                callback.success(null)
            } catch (_: Exception) {
                // Ignore if the FlutterEngine binary messenger is already torn down.
            }
        }
        super.onDestroy()
    }

    private fun openNotificationSettings(result: MethodChannel.Result) {
        try {
            val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
            }
            startActivity(intent)
            result.success(true)
        } catch (_: Exception) {
            try {
                val fallback = Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.fromParts("package", packageName, null)
                )
                startActivity(fallback)
                result.success(true)
            } catch (_: Exception) {
                result.success(false)
            }
        }
    }
}
