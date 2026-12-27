package com.familyshield.agent.sos

import android.content.Context
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * #1507 (S2, child 1499, 4 Dec): hands every stored SOS back to WorkManager.
 *
 * Called from `FamilyShieldApp.onCreate` and `BootReceiver` — the two moments an app whose jobs were
 * dropped gets to run again. `enqueueUniqueWork(..., KEEP)` makes a re-queue a no-op whenever the
 * live chain still holds that link, so the normal case costs one lookup and nothing else.
 *
 * Logs stay status-only (#1305 item 27): a count, never a dedupe key, a device id or a title.
 */
object SosPendingRequeue {

    private const val TAG = "SosPendingRequeue"

    /** A process-wide IO scope: the work outlives the Activity that opened the app. */
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    fun schedule(context: Context) {
        val app = context.applicationContext
        SosReconnect.attach(app)
        scope.launch {
            val pending = runCatching { SosPendingStore.pending(app) }.getOrElse {
                Log.w(TAG, "sos pending records could not be read")
                return@launch
            }
            var queuedCount = 0
            var failed = 0
            for (queued in pending) {
                if (SosRetryWorker.requeue(app, queued)) queuedCount++ else failed++
            }
            if (queuedCount > 0 || failed > 0) {
                Log.i(TAG, "sos pending requeue queued=$queuedCount failed=$failed")
            }
        }
    }
}
