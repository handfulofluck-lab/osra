package com.familyshield.agent.receivers

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.familyshield.agent.BuildConfig
import com.familyshield.agent.data.AgentSettings
import com.familyshield.agent.di.WorkerEntryPoint
import com.familyshield.agent.network.ApiService
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Feature #8 install approval (detect -> alert): on PACKAGE_ADDED, hands the event to
 * [InstallAlertDelivery], which owns the F6 genuine-install check, the 24 h throttle, the payload and
 * the dedupe key. The parent "deny" path is unchanged: a block rule from the Parent is enforced
 * through the normal rules sync, not here.
 *
 * NOTE: the alert fires after install (Android delivers no pre-install approval broadcast to
 * non-system apps) — approval is retrospective: the parent sees the alert and can block the app.
 */
class PackageAddedReceiver : BroadcastReceiver() {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override fun onReceive(context: Context, intent: Intent) {
        // osra-security#8 F6: exported for the system's broadcast, so the one action only.
        if (!BroadcastGate.accepts(Intent.ACTION_PACKAGE_ADDED, intent.action)) return
        val packageId = intent.data?.schemeSpecificPart ?: return
        val replacing = intent.getBooleanExtra(Intent.EXTRA_REPLACING, false)
        val entryPoint = EntryPointAccessors.fromApplication(context, WorkerEntryPoint::class.java)
        // NOTE: goAsync keeps the broadcast alive for the (best-effort) network call.
        val pending = goAsync()
        scope.launch {
            try {
                deliverInstall(
                    context = context,
                    packageId = packageId,
                    replacing = replacing,
                    api = entryPoint.apiService(),
                    settings = entryPoint.agentSettings(),
                )
            } finally {
                pending.finish()
            }
        }
    }

    private companion object {
        const val TAG = "PackageAddedReceiver"

        /**
         * The entry point every producer uses: one delivery object, so the accessibility service, the
         * foreground service and the catch-up cannot drift apart in what they check.
         */
        suspend fun deliverInstall(
            context: Context,
            packageId: String,
            replacing: Boolean,
            api: ApiService,
            settings: AgentSettings,
        ) {
            val outcome = InstallAlertDelivery(context, api, settings).deliverFromBroadcast(packageId, replacing)
            if (outcome == InstallAlertDelivery.Outcome.RETRYABLE) {
                Log.w(
                    TAG,
                    if (BuildConfig.DEBUG) {
                        "install alert for $packageId not settled; the catch-up tick will retry"
                    } else {
                        "install alert not settled; the catch-up tick will retry"
                    },
                )
            }
        }
    }
}
