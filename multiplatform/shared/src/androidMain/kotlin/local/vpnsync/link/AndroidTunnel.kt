package local.vpnsync.link

import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.annotation.RequiresApi
import java.net.UnknownHostException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.withContext
import local.vpnsync.platform.ActivityBridge

/**
 * The VPN of the phone and the TV: one tunnel at a time, of any of [types], in one of the app's own two libraries ([Native],
 * and [OpenVpnNative] for OpenVPN) and on its own VPN service ([TunnelService]). (What blocks is Android itself:
 * LinkOptions.block is nothing here.)
 *
 * **Who does what.** Putting up and taking down happen under one lock ([OneTunnel.turn]), one after the other and never on the main
 * thread, and only there does what is running change. So a tunnel is stopped once, and neither library gets one while there is
 * another in either. Everything else only reads that: looking at the figures, and telling the library of another network,
 * may come with the number of a tunnel that is gone by then, which the library knows and says.
 *
 * **When Android ends it** (another VPN app, its settings, the service going) the word comes on the main thread, at any time.
 * It isn't waited for there: the service counts it ([TunnelService.ends]), so from that moment [stats] says that there's
 * no tunnel, and the taking down gets in line for the lock. If it comes while a tunnel is on its way up, that one is made at
 * a number that is over, and goes the same way right after.
 *
 * **protect** is called by the library on the thread that starts the tunnel or tells of another network. It only asks
 * Android, and waits for nothing of this. The same goes for all that OpenVPN's calls, on its own thread ([OpenVpnLink]).
 */
class AndroidTunnel(
    private val app: Context, private val bridge: ActivityBridge,
    /** The profiles come from someone else, over the home network, as a TV's do: a link's name may then not lead back into it. */
    private val fromOutside: Boolean = false,
) : LinkEngine {
    override val types: Set<LinkType> get() = setOf(LinkType.WireGuard, LinkType.AmneziaWG, LinkType.Reality, LinkType.Hysteria2, LinkType.Shadowsocks, LinkType.OpenVPN)

    /** (OpenVPN's library is the one that can end for good after it was up; the others go on trying for as long as they're there.) */
    override val keepsShut: Boolean get() = true

    /** (When Android's answer is yes, another app that is the VPN stops being it at that moment: only asked when connecting comes next.) */
    override fun allowed(): Boolean = try { VpnService.prepare(app) == null } catch (_: Exception) { false }

    override suspend fun ask(): Boolean {
        val question = try { VpnService.prepare(app) } catch (_: Exception) { return false } ?: return true
        bridge.result(question)
        return allowed()
    }

    override suspend fun up(profile: String, options: LinkOptions): Unit = up(TypedProfile(LinkType.WireGuard, profile), options)

    override suspend fun up(profile: TypedProfile, options: LinkOptions): Unit = withContext(Dispatchers.IO) {
        try {
            // (what let nothing out until now goes on so, whatever comes of this. So does one that was connected before Android ended the app)
            val empty = if (options.hold && profile.type == LinkType.OpenVPN) TunSpec.meanwhile(LinkProfile.chosenApps(options, app.packageName, ::installed)) else null
            val shut = one.shut(empty, around)
            // (the name first: it's asked for through what is up, and that stays when it isn't found. The library too: a
            // tun that nobody reads would take everything and lead nowhere)
            val ready = ready(profile, options, app.packageName, fromOutside, shut, lookUp = if (shut) names::outside else names::usual, installed = ::installed)
            if (ready.kind == Ready.OPENVPN) OpenVpnNative.load() else Native.load()
            one.up(ready, around, options.hold)
            Log.i(TunnelService.TAG, "up: ${profile.type.id}")
        } catch (e: CancellationException) { throw e
        } catch (e: LinkFailed) { Log.w(TunnelService.TAG, "not up: ${profile.type.id}, ${e.why}"); one.failed(e); throw e
        } catch (e: Exception) { throw other(e).also(one::failed) } catch (e: LinkageError) { throw other(e).also(one::failed) }
    }

    override fun shut(): Boolean = one.shut
    override suspend fun stopTrying() { withContext(Dispatchers.IO) { one.shut(null, around) } }

    // MARK: the server's name

    private val names = Names { host -> under().asSequence().mapNotNull { try { it.getAllByName(host) } catch (_: UnknownHostException) { null } }.firstOrNull() ?: throw UnknownHostException() }

    /**
     * The networks under the VPN, those that lead to the internet first. The app that is the VPN may ask on them for itself, past its own
     * tun; no other app's questions go there for it.
     */
    @Suppress("DEPRECATION")
    private fun under(): List<Network> {
        val cm = app.getSystemService(ConnectivityManager::class.java)
        return cm.allNetworks.mapNotNull { n -> cm.getNetworkCapabilities(n)?.let { n to it } }
            .filter { (_, c) -> c.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) && c.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN) }
            .sortedByDescending { (_, c) -> (if (c.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) 2 else 0) + if (c.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)) 1 else 0 }
            .map { it.first }
    }

    /** (the kind of thing it was, and not its words: what they quote may be of the profile) */
    private fun other(e: Throwable): LinkFailed {
        Log.w(TunnelService.TAG, "not up: ${e.javaClass.simpleName}")
        return LinkFailed(LinkFailed.Why.Other, e)
    }

    /**
     * Down, and the service gone with it. Android ends the service a moment later, and as it goes it ends whatever
     * tunnel there is then: one put up meanwhile would be that one.
     */
    override suspend fun down(): Unit = withContext(Dispatchers.IO) { one.down() }

    override suspend fun stats(): LinkStats? = withContext(Dispatchers.IO) { one.stats() }

    private fun installed(name: String): Boolean = try { app.packageManager.getApplicationInfo(name, 0); true } catch (_: PackageManager.NameNotFoundException) { false }

    // MARK: another network

    /**
     * Tells the library when the device is on another network, for as long as the tunnel is up ([followNetworks] says when).
     * Android itself sends what a socket outside the VPN sends over the network that is there now; what is missing without
     * this is the word to the server, which goes on sending to the old address until something comes from the new one.
     * [cuts]: the word ends every connection through the tunnel, as with Xray, or the tunnel's own, as with OpenVPN, so it's
     * only said when it has to be.
     */
    private suspend fun tellOfNetworks(cuts: Boolean, changed: () -> Int) = followNetworks(if (cuts && Build.VERSION.SDK_INT >= 31) network() else networks(), cuts) {
        changed().also { Log.i(TunnelService.TAG, "another network: $it") }
    }

    /**
     * Only the network that Android sends over now: with mobile data on beside the Wi-Fi, what becomes of it there is
     * nothing to a tunnel over the Wi-Fi. (Android tells that of the network under a VPN from Android 12 on.)
     */
    @RequiresApi(31)
    private fun network(): Flow<Map<Network, Boolean>> = callbackFlow {
        val cm = app.getSystemService(ConnectivityManager::class.java)
        val seen = object : ConnectivityManager.NetworkCallback() {
            private var now: Network? = null
            override fun onAvailable(n: Network) { if (now != n) { now = n; trySend(mapOf(n to true)) } }
            override fun onLost(n: Network) { if (now == n) { now = null; trySend(emptyMap()) } }
        }
        val asked = try { cm.registerBestMatchingNetworkCallback(internet(), seen, Handler(Looper.getMainLooper())); true }
            catch (e: RuntimeException) { Log.w(TunnelService.TAG, "the network: ${e.javaClass.simpleName}"); false }
        awaitClose { if (asked) cm.unregisterNetworkCallback(seen) }
    }.conflate()

    /** (a request leaves VPNs out unless it asks for them) */
    private fun internet() = NetworkRequest.Builder().addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build()

    /** The networks under the VPN, and whether each leads to the internet as far as Android knows. */
    private fun networks(): Flow<Map<Network, Boolean>> = callbackFlow {
        val cm = app.getSystemService(ConnectivityManager::class.java)
        val there = mutableMapOf<Network, Boolean>()
        // (Android calls these one after the other, on a thread of its own)
        val seen = object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(n: Network, c: NetworkCapabilities) = say { there[n] = c.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) }
            override fun onLost(n: Network) = say { there.remove(n) }
            private fun say(what: () -> Unit) { val was = there.toMap(); what(); if (there != was) trySend(there.toMap()) }
        }
        // (without an answer it goes on as it is: see [follow])
        val asked = try {
            cm.registerNetworkCallback(internet(), seen); true
        } catch (e: RuntimeException) { Log.w(TunnelService.TAG, "the networks: ${e.javaClass.simpleName}"); false }
        awaitClose { if (asked) cm.unregisterNetworkCallback(seen) }
    }.conflate()

    /** Android, and the two libraries, for [OneTunnel]. */
    private val around = object : Around {
        override fun allowed() = VpnService.prepare(app) == null
        override suspend fun come(): Place? = TunnelService.come(app)
        override suspend fun leave() = TunnelService.go(app)
        // (each is loaded once it's asked for something: whoever connects with the one doesn't need the other)
        override val goLibrary = object : GoLibrary {
            override fun start(kind: Int, fd: Int, settings: String, protector: Any) = Native.start(kind, fd, settings, protector)
            override fun stats(handle: Int, into: LongArray) = Native.stats(handle, into)
            override fun networkChanged(handle: Int) = Native.networkChanged(handle)
            override fun stop(handle: Int) = Native.stop(handle)
        }
        override val openVpn = object : OpenVpnLibrary {
            override fun start(profile: ByteArray, calls: OpenVpnNative.Calls) = OpenVpnNative.start(profile, calls)
            override fun stats(handle: Int, into: LongArray) = OpenVpnNative.stats(handle, into)
            override fun reconnect(handle: Int) = OpenVpnNative.reconnect(handle)
            override fun stop(handle: Int) = OpenVpnNative.stop(handle)
        }
        override fun awake() = SystemClock.uptimeMillis()
        override suspend fun networks(cuts: Boolean, changed: () -> Int) = tellOfNetworks(cuts, changed)
        override suspend fun sleeps(answered: () -> Long, reconnect: () -> Unit) =
            reconnectAfterSleep(asleep = { SystemClock.elapsedRealtime() - SystemClock.uptimeMillis() }, now = System::currentTimeMillis, answered, reconnect)
        override fun say(what: String) { Log.i(TunnelService.TAG, what) }
    }

    companion object {
        // (the process has one of each library and one service, so also only one of this, whoever makes this class)
        private val one = OneTunnel(CoroutineScope(SupervisorJob() + Dispatchers.IO))

        /** The service was told that it's no longer the VPN, or is going. On the main thread: the taking down is left to another. */
        internal fun over() = one.over()

        /**
         * [started] is told when Android starts the VPN service by itself (Always-on VPN): the app has to put its tunnel up
         * then. To be said as the process starts, since Android may start it for just that.
         */
        fun onAlwaysOn(started: () -> Unit) { TunnelService.onAlwaysOn = started }
    }
}
