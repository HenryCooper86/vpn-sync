package local.vpnsync.link

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper

/**
 * Tells [seen], on the main thread, which network the phone is on under any VPN, and the Wi-Fi's name where Android gives
 * it: with the precise location permission, the location switched on, and the app in front or a service of the type
 * "location" begun while it was. Android decides that as it hands each word over, so [start] asks anew.
 */
class AndroidNets(private val app: Context, private val seen: (Net) -> Unit) {
    private val cm = app.getSystemService(ConnectivityManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private val nets = mutableMapOf<Network, NetworkCapabilities>()
    private var callback: ConnectivityManager.NetworkCallback? = null

    fun start() {
        stop()
        val cb = if (Build.VERSION.SDK_INT >= 31) object : ConnectivityManager.NetworkCallback(FLAG_INCLUDE_LOCATION_INFO) {
            override fun onCapabilitiesChanged(n: Network, c: NetworkCapabilities) = changed(n, c)
            override fun onLost(n: Network) = changed(n, null)
        } else object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(n: Network, c: NetworkCapabilities) = changed(n, c)
            override fun onLost(n: Network) = changed(n, null)
        }
        // (a request leaves VPNs out unless it asks for them)
        val asked = NetworkRequest.Builder().addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build()
        runCatching { cm.registerNetworkCallback(asked, cb, main); callback = cb; say(SETTLE_MS) }
    }

    fun stop() {
        callback?.let { runCatching { cm.unregisterNetworkCallback(it) } }
        callback = null; nets.clear(); main.removeCallbacks(tell)
    }

    /** Another VPN than none is up (ours too, while it is). */
    @Suppress("DEPRECATION")
    fun vpnUp(): Boolean = cm.allNetworks.any { cm.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true }

    private fun changed(n: Network, c: NetworkCapabilities?) {
        if (c == null) nets.remove(n) else nets[n] = c
        say(SETTLE_MS)
    }

    // (going from one network to another takes a few words; the last one counts)
    private fun say(after: Long) { main.removeCallbacks(tell); main.postDelayed(tell, after) }

    private val tell = Runnable {
        fun on(t: Int) = nets.values.firstOrNull { it.hasTransport(t) }
        val wifi = on(NetworkCapabilities.TRANSPORT_WIFI)
        seen(when {
            wifi != null -> Net.Wifi(name(wifi))
            nets.isNotEmpty() -> Net.Other
            else -> Net.None
        })
    }

    @Suppress("DEPRECATION")
    private fun name(c: NetworkCapabilities): String? {
        val said = if (Build.VERSION.SDK_INT >= 31) (c.transportInfo as? WifiInfo)?.ssid
            else runCatching { app.getSystemService(WifiManager::class.java)?.connectionInfo?.ssid }.getOrNull()
        return said?.removeSurrounding("\"")?.takeIf { it.isNotEmpty() && it != UNKNOWN }
    }

    private companion object {
        const val SETTLE_MS = 2_000L
        /** WifiManager.UNKNOWN_SSID, which is only there from Android 11. */
        const val UNKNOWN = "<unknown ssid>"
    }
}
