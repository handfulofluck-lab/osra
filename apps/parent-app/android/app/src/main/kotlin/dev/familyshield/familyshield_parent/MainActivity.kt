package dev.familyshield.familyshield_parent

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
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
        private const val POST_NOTIFICATIONS = "android.permission.POST_NOTIFICATIONS"
        private const val REQ_POST_NOTIFICATIONS = 41173
    }

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingShareResult: MethodChannel.Result? = null
    private var shareAwaitingReturn = false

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
        if (pendingShareResult != null) {
            // A second call while the chooser is in hand must not open another sheet.
            result.success("ambiguous")
            return
        }
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
        }
        val chooser = Intent.createChooser(send, null)
        pendingShareResult = result
        shareAwaitingReturn = false
        try {
            startActivity(chooser)
        } catch (_: ActivityNotFoundException) {
            pendingShareResult = null
            result.success("unavailable")
        } catch (_: Exception) {
            pendingShareResult = null
            result.success("failed")
        }
    }

    // Android sharesheet does not report delivery or a reliable cancellation result.
    // Keep the Dart guard held from the launch handoff until the user returns to this
    // Activity, then report only that the chooser was presented.
    override fun onPause() {
        super.onPause()
        if (pendingShareResult != null) shareAwaitingReturn = true
    }

    override fun onResume() {
        super.onResume()
        if (pendingShareResult != null && shareAwaitingReturn) {
            val callback = pendingShareResult
            pendingShareResult = null
            shareAwaitingReturn = false
            callback?.success("presented")
        }
    }

    override fun onDestroy() {
        val shareCallback = pendingShareResult
        pendingShareResult = null
        shareAwaitingReturn = false
        if (shareCallback != null) {
            try {
                shareCallback.success("ambiguous")
            } catch (_: Exception) {
                // Ignore if the FlutterEngine binary messenger is already torn down.
            }
        }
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
