package com.familyshield.agent.sos

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.util.Log
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/** Wakes durable SOS work on reconnect without relying on JobScheduler's network classification. */
internal object SosReconnect {
    private data class Pending(val request: SosAlertCodec.Queued, val progress: SosDeliveryProgress)

    private val pending = ConcurrentHashMap<String, Pending>()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var watching = false

    fun track(context: Context, request: SosAlertCodec.Queued, progress: SosDeliveryProgress) {
        val key = request.alert.dedupeKey ?: return
        pending[key] = Pending(request, progress)
        progress.queued()
        watch(context.applicationContext)
    }

    fun finish(key: String?, status: SosDeliveryProgress.Status) {
        val progress = key?.let { pending.remove(it)?.progress } ?: return
        if (status.notSent) progress.failed(status) else progress.delivered()
    }

    @Synchronized
    private fun watch(context: Context) {
        if (watching) return
        val connectivity = context.getSystemService(ConnectivityManager::class.java) ?: return
        try {
            connectivity.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                private var validatedNetwork: Network? = null

                override fun onAvailable(network: Network) = wake(context)

                override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                    if (capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) {
                        if (validatedNetwork != network) {
                            validatedNetwork = network
                            wake(context)
                        }
                    } else {
                        onLost(network)
                    }
                }

                override fun onLost(network: Network) {
                    if (validatedNetwork == network) validatedNetwork = null
                }
            })
            watching = true
        } catch (err: RuntimeException) {
            Log.w("SosReconnect", "sos reconnect callback unavailable (${err.javaClass.simpleName})")
        }
    }

    private fun wake(context: Context) {
        // Also one that is too old: the worker alone ends an SOS, so that the child is told in one place (#2030).
        for ((key, entry) in pending) {
            scope.launch {
                if (pending[key] === entry) SosRetryWorker.enqueueReconnect(context, entry.request)
            }
        }
    }
}
