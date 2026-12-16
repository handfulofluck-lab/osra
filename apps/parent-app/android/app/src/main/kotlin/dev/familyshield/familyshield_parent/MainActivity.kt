package dev.familyshield.familyshield_parent

import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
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
        private const val SHARE_CHOSEN_ACTION_PREFIX = "dev.familyshield.parent.SHARE_CHOSEN_"
        private const val SHARE_TIMEOUT_MS = 60_000L
        private const val POST_NOTIFICATIONS = "android.permission.POST_NOTIFICATIONS"
        private const val REQ_POST_NOTIFICATIONS = 41173
    }

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingShareResult: MethodChannel.Result? = null
    private var pendingShareRequestId = 0
    private var nextShareRequestId = 0
    private var shareChosen = false
    private var shareAwaitingPause = false
    private var shareAwaitingFocus = false
    private var shareReceiver: BroadcastReceiver? = null
    private var shareTimeout: Runnable? = null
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
        if (pendingShareResult != null) {
            // A second call while the chooser is in hand must not open another sheet.
            result.success("ambiguous")
            return
        }
        val requestId = ++nextShareRequestId
        val action = "$SHARE_CHOSEN_ACTION_PREFIX$requestId"
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (intent?.action != action) return
                if (pendingShareRequestId != requestId || pendingShareResult == null) return
                // The system reports which component was chosen; this is not delivery proof.
                shareChosen = true
            }
        }
        val chosenIntent = PendingIntent.getBroadcast(
            this,
            requestId,
            Intent(action).setPackage(packageName),
            PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
        }
        val chooser = Intent.createChooser(send, null, chosenIntent.intentSender)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(receiver, IntentFilter(action), RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                registerReceiver(receiver, IntentFilter(action))
            }
        } catch (_: Exception) {
            result.success("failed")
            return
        }
        pendingShareResult = result
        pendingShareRequestId = requestId
        shareChosen = false
        shareAwaitingPause = false
        shareAwaitingFocus = false
        shareReceiver = receiver
        val timeout = Runnable {
            if (pendingShareRequestId == requestId && pendingShareResult != null) {
                settleShare("ambiguous")
            }
        }
        shareTimeout = timeout
        mainHandler.postDelayed(timeout, SHARE_TIMEOUT_MS)
        try {
            startActivity(chooser)
        } catch (_: ActivityNotFoundException) {
            settleShare("unavailable")
        } catch (_: Exception) {
            settleShare("failed")
        }
    }

    private fun settleShare(outcome: String) {
        val result = pendingShareResult ?: return
        pendingShareResult = null
        pendingShareRequestId = 0
        shareChosen = false
        shareAwaitingPause = false
        shareAwaitingFocus = false
        shareTimeout?.let { mainHandler.removeCallbacks(it) }
        shareTimeout = null
        shareReceiver?.let { receiver ->
            try {
                unregisterReceiver(receiver)
            } catch (_: IllegalArgumentException) {
                // Already unregistered after Activity teardown.
            } catch (_: Exception) {
                // Ignore if the process is winding down.
            }
        }
        shareReceiver = null
        try {
            // Exactly one result per request; callbacks for an old request are ignored.
            result.success(outcome)
        } catch (_: Exception) {
            // Ignore if the FlutterEngine binary messenger is already torn down.
        }
    }

    private fun settleShareOnReturn() {
        if (pendingShareResult == null) return
        // Never infer delivery: only a chosen-component callback maps to presented;
        // a lifecycle-only return with no reliable chosen signal is ambiguous.
        settleShare(if (shareChosen) "presented" else "ambiguous")
    }

    override fun onPause() {
        super.onPause()
        if (pendingShareResult != null) shareAwaitingPause = true
    }

    override fun onResume() {
        super.onResume()
        if (pendingShareResult != null && shareAwaitingPause) settleShareOnReturn()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (pendingShareResult == null) return
        if (!hasFocus) {
            shareAwaitingFocus = true
        } else if (shareAwaitingFocus) {
            settleShareOnReturn()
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
