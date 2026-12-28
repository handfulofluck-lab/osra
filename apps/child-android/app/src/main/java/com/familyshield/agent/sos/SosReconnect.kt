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
    @Volatile private var app: Context? = null

    /** From the start of the app, so an SOS of an earlier process can end its second wake-up too. */
    fun attach(context: Context) {
        app = context.applicationContext
    }

    /** Before the SOS is stored: an alarm without a record sends nothing, a record without an alarm could wait long. */
    fun armSecondWake(key: String) {
        app?.let { SosSecondWake.arm(it, key) }
    }

    fun track(context: Context, request: SosAlertCodec.Queued, progress: SosDeliveryProgress) {
        val key = request.alert.dedupeKey ?: return
        attach(context)
        pending[key] = Pending(request, progress)
        progress.queued()
        watch(context.applicationContext)
    }

    fun finish(key: String?, delivered: Boolean) {
        key ?: return
        app?.let { SosSecondWake.end(it, key) }
        val progress = pending.remove(key)?.progress ?: return
        if (delivered) progress.delivered() else progress.failed()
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

    private fun wake(context: Context) =
        wake(ageMs = { it.ageMs(context) }) { SosRetryWorker.enqueueReconnect(context, it) }

    /** Sends every pending SOS that is still worth it, and ends the others. */
    internal fun wake(ageMs: (SosAlertCodec.Queued) -> Long, enqueue: suspend (SosAlertCodec.Queued) -> Unit) {
        for ((key, entry) in pending) {
            if (SosDeliveryPolicy.shouldKeepRetrying(ageMs(entry.request))) {
                scope.launch {
                    if (pending[key] === entry) enqueue(entry.request)
                }
            } else if (pending.remove(key, entry)) {
                entry.progress.failed()
            }
        }
    }
}
