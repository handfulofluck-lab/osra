package com.familyshield.agent.sos

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import org.junit.Assert.assertEquals
import org.junit.Test
import org.mockito.ArgumentMatchers.any
import org.mockito.Mockito.doThrow
import org.mockito.Mockito.mock
import org.mockito.Mockito.`when`

/**
 * #2030: "Your phone has no internet" may only be said when no network is connected.
 *
 * Mutants: count OSRA's own VPN as internet; report "none" when one of two networks is lost.
 */
class SosInternetTest {

    private val seen = mutableListOf<Boolean>()
    private val connectivity = mock(ConnectivityManager::class.java)
    private val context = mock(Context::class.java).also {
        `when`(it.getSystemService(ConnectivityManager::class.java)).thenReturn(connectivity)
    }

    private fun network(internet: Boolean, vpn: Boolean): Network {
        val network = mock(Network::class.java)
        val capabilities = mock(NetworkCapabilities::class.java)
        `when`(capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)).thenReturn(internet)
        `when`(capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)).thenReturn(!vpn)
        `when`(connectivity.getNetworkCapabilities(network)).thenReturn(capabilities)
        return network
    }

    private fun startsWith(vararg networks: Network): Boolean {
        seen.clear()
        @Suppress("DEPRECATION")
        `when`(connectivity.allNetworks).thenReturn(arrayOf(*networks))
        SosInternet.watch(context) { seen += it }
        return seen.last()
    }

    @Test
    fun `only a connected network that is not our VPN counts`() {
        assertEquals(false, startsWith())
        assertEquals(false, startsWith(network(internet = true, vpn = true)))
        assertEquals(false, startsWith(network(internet = false, vpn = false)))
        assertEquals(true, startsWith(network(internet = true, vpn = true), network(internet = true, vpn = false)))
    }

    @Test
    fun `losing one of two networks is not losing the internet`() {
        val (wifi, mobile) = List(2) { mock(Network::class.java) }
        val callback = SosInternet { seen += it }
        callback.onAvailable(wifi)
        callback.onAvailable(mobile)
        callback.onLost(wifi)
        callback.onLost(mobile)
        callback.onAvailable(wifi)
        assertEquals(listOf(true, true, true, false, true), seen)
    }

    @Test
    fun `when the phone does not answer, nothing claims that there is no internet`() {
        doThrow(SecurityException("test")).`when`(connectivity)
            .registerNetworkCallback(any(), any<ConnectivityManager.NetworkCallback>())
        assertEquals(true, startsWith())
    }
}
