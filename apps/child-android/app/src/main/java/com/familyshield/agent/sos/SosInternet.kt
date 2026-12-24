package com.familyshield.agent.sos

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.util.Log
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext

/**
 * Whether the phone may have internet, only to choose the words after an SOS. It never decides whether an SOS is sent.
 *
 * False means that no network is connected at all, which is when "Your phone has no internet" is certainly true. A
 * Wi-Fi that leads nowhere counts as true. OSRA's own VPN does not count: it stays up without a network.
 */
internal class SosInternet(private val onChange: (Boolean) -> Unit) : ConnectivityManager.NetworkCallback() {

    private val networks = mutableSetOf<Network>()

    @Synchronized
    override fun onAvailable(network: Network) {
        networks += network
        onChange(true)
    }

    @Synchronized
    override fun onLost(network: Network) {
        networks -= network
        onChange(networks.isNotEmpty())
    }

    companion object {
        /** Starts watching and returns how to stop. When that is not possible, nothing claims that there is no internet. */
        fun watch(context: Context, onChange: (Boolean) -> Unit): () -> Unit {
            val connectivity = context.getSystemService(ConnectivityManager::class.java) ?: return {}
            val callback = SosInternet(onChange)
            try {
                // Without a network the callback never speaks, so look once before it starts.
                onChange(now(connectivity))
                // The default request asks for internet and leaves VPNs out.
                connectivity.registerNetworkCallback(NetworkRequest.Builder().build(), callback)
                return { runCatching { connectivity.unregisterNetworkCallback(callback) } }
            } catch (err: RuntimeException) {
                Log.w("SosInternet", "network state unavailable (${err.javaClass.simpleName})")
                onChange(true)
                return {}
            }
        }

        fun now(context: Context): Boolean = runCatching {
            context.getSystemService(ConnectivityManager::class.java)?.let { now(it) }
        }.getOrNull() ?: true

        @Suppress("DEPRECATION")
        private fun now(connectivity: ConnectivityManager): Boolean =
            connectivity.allNetworks.any { connectivity.getNetworkCapabilities(it).mayHaveInternet() }

        private fun NetworkCapabilities?.mayHaveInternet(): Boolean =
            this != null && hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
    }
}

@Composable
internal fun rememberMayHaveInternet(): Boolean {
    val context = LocalContext.current.applicationContext
    var internet by remember { mutableStateOf(true) }
    DisposableEffect(context) {
        val stop = SosInternet.watch(context) { internet = it }
        onDispose { stop() }
    }
    return internet
}
