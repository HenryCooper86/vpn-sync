package local.vpnsync.platform

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import local.vpnsync.model.Protection.Resolver
import local.vpnsync.model.Protection.Resolver.Side
import local.vpnsync.probe.DeviceNet
import local.vpnsync.probe.Route
import local.vpnsync.probe.SystemProxy

/**
 * This phone's way out, for "Am I Protected?", with the permission the app has already (ACCESS_NETWORK_STATE). The
 * app's own sockets go where other apps' do (none of them is bound to a network here).
 */
class AndroidDeviceNet(private val context: Context) : DeviceNet {
    private val connectivity: ConnectivityManager? get() = context.getSystemService(ConnectivityManager::class.java)

    override fun side(address: String): Side? = Route.side(address) { Route.tunnelName(it.name) }

    override fun tunnelOn(): Boolean {
        val cm = connectivity
        val active = cm?.activeNetwork?.let { cm.getNetworkCapabilities(it) }
        return active?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true || side("1.1.1.1") == Side.inside
    }

    // (Android's HTTP client takes the default proxy by itself)
    override fun proxy(): SystemProxy? = connectivity?.defaultProxy?.let { SystemProxy() }

    override fun resolvers(): List<Resolver> {
        val cm = connectivity ?: return emptyList()
        val link = cm.activeNetwork?.let { cm.getLinkProperties(it) } ?: return emptyList()
        val found = link.dnsServers.mapNotNull { a ->
            val text = a.hostAddress ?: return@mapNotNull null
            side(text)?.let { Resolver(text.substringBefore('%'), it) }
        }
        // With Private DNS the names are asked encrypted, and perhaps not of these: they say something only when all of
        // them are inside the VPN. Otherwise it isn't known, which is no leak.
        val private = Build.VERSION.SDK_INT >= 28 && link.isPrivateDnsActive
        return if (private && found.any { it.side != Side.inside }) emptyList() else found
    }
}
