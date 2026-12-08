package local.vpnsync.platform

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import java.net.DatagramSocket
import java.net.Socket
import local.vpnsync.probe.PhysicalNetwork
import local.vpnsync.tr

/**
 * The network under any VPN, for the port checks: as on the iPhone, a port's dot says whether that VPN answers
 * from this Wi-Fi or cellular network itself, so a VPN that's on must not carry the probes. The sockets are
 * bound to the network that isn't a VPN (Wi-Fi first, then Ethernet, then cellular).
 */
class AndroidPhysicalNetwork private constructor(private val network: Network?, override val name: String) : PhysicalNetwork {
    override fun bind(socket: Socket) { network?.bindSocket(socket) }
    override fun bind(socket: DatagramSocket) { network?.bindSocket(socket) }

    companion object {
        fun current(context: Context): PhysicalNetwork {
            val cm = context.getSystemService(ConnectivityManager::class.java) ?: return AndroidPhysicalNetwork(null, tr("this network"))
            @Suppress("DEPRECATION")
            val all = cm.allNetworks.mapNotNull { n -> cm.getNetworkCapabilities(n)?.let { n to it } }
                .filter { (_, c) -> c.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN) && c.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) }
            fun pick(t: Int) = all.firstOrNull { it.second.hasTransport(t) }?.first
            pick(NetworkCapabilities.TRANSPORT_WIFI)?.let { return AndroidPhysicalNetwork(it, tr("Wi-Fi")) }
            pick(NetworkCapabilities.TRANSPORT_ETHERNET)?.let { return AndroidPhysicalNetwork(it, tr("Ethernet")) }
            pick(NetworkCapabilities.TRANSPORT_CELLULAR)?.let { return AndroidPhysicalNetwork(it, tr("cellular")) }
            return AndroidPhysicalNetwork(null, tr("this network"))
        }
    }
}
