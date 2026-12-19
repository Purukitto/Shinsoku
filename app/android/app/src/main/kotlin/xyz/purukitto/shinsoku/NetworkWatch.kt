package xyz.purukitto.shinsoku

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel

/**
 * Tells Dart whether the phone is online and whether its connection is
 * metered (mobile data, or Wi-Fi marked as metered), for downloading only on
 * Wi-Fi. Runs with the process, so it keeps telling while the app is closed
 * and downloads carry on in the background.
 */
class NetworkWatch(context: Context, private val channel: MethodChannel) {
    private val connectivity = context.getSystemService(ConnectivityManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private var last: Map<String, Boolean>? = null

    init {
        connectivity.registerDefaultNetworkCallback(
            object : ConnectivityManager.NetworkCallback() {
                override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) = report(caps)

                override fun onLost(network: Network) = report(null)
            },
        )
    }

    /** As things stand now. */
    fun state(): Map<String, Boolean> = describe(connectivity.getNetworkCapabilities(connectivity.activeNetwork))

    private fun report(caps: NetworkCapabilities?) {
        val now = describe(caps)
        main.post {
            if (now == last) return@post
            last = now
            channel.invokeMethod("changed", now)
        }
    }

    private fun describe(caps: NetworkCapabilities?): Map<String, Boolean> {
        val online = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
        // Android counts a network unmetered only when it says so: Wi-Fi and
        // Ethernet, unless marked otherwise; mobile data never
        val metered = online && !caps!!.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) &&
            !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_TEMPORARILY_NOT_METERED)
        return mapOf("online" to online, "metered" to metered)
    }
}
