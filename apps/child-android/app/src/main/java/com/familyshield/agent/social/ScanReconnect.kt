package com.familyshield.agent.social

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.util.Log

/**
 * #1900: sends the waiting chat lines as soon as the phone is online again, instead of at the next retry or the
 * 15-minute sweep. Watching starts with the first flush that fails on the way and lasts as long as the process.
 */
internal class ScanReconnect(private val context: Context) {
    private var watching = false

    @Synchronized
    fun watch(onReconnect: () -> Unit) {
        if (watching) return
        val connectivity = context.getSystemService(ConnectivityManager::class.java) ?: return
        try {
            val current = connectivity.activeNetwork
            val edge = ReconnectEdge(
                current = current,
                validated = connectivity.getNetworkCapabilities(current)
                    ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true,
            )
            connectivity.registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    if (edge.available(network)) onReconnect()
                }

                override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                    if (edge.validated(network, capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED))) {
                        onReconnect()
                    }
                }

                override fun onLost(network: Network) = edge.lost(network)
            })
            watching = true
        } catch (err: RuntimeException) {
            Log.w("ScanReconnect", "reconnect callback unavailable (${err.javaClass.simpleName})")
        }
    }
}

/**
 * Tells a real reconnect from Android's report of the network that was already there when watching began.
 * Without this, a server fault on a phone that is online would send the queue again at once.
 */
internal class ReconnectEdge<N : Any>(private var current: N?, private var validated: Boolean) {
    @Synchronized
    fun available(network: N): Boolean {
        if (network == current) return false
        current = network
        validated = false
        return true
    }

    @Synchronized
    fun validated(network: N, isValidated: Boolean): Boolean {
        val gained = isValidated && (network != current || !validated)
        current = network
        validated = isValidated
        return gained
    }

    @Synchronized
    fun lost(network: N) {
        if (network != current) return
        current = null
        validated = false
    }
}
