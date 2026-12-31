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
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import androidx.annotation.RequiresApi
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import local.vpnsync.platform.ActivityBridge

/**
 * The VPN of the phone and the TV: one tunnel at a time, of any of [types], in one of the app's own two libraries ([Native],
 * and [OpenVpnNative] for OpenVPN) and on its own VPN service ([TunnelService]). (What blocks is Android itself:
 * LinkOptions.block is nothing here.)
 *
 * **Who does what.** Putting up and taking down happen under one lock ([turn]), one after the other and never on the main
 * thread, and only there does [running] change. So a tunnel is stopped once, and neither library gets one while there is
 * another in either. Everything else only reads [running]: looking at the figures, and telling the library of another network,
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
            // (the name first: it's asked for through what is up, and that stays when it isn't found. The library too: a
            // tun that nobody reads would take everything and lead nowhere)
            val ready = ready(profile, options, app.packageName, fromOutside, installed = ::installed)
            if (ready.kind == Ready.OPENVPN) OpenVpnNative.load() else Native.load()
            turn.withLock {
                if (VpnService.prepare(app) != null) throw LinkFailed(LinkFailed.Why.NotAllowed)
                if (running != null) takeDown(app)
                try { bringUp(ready) } catch (e: Exception) { TunnelService.go(app); throw e }
            }
            Log.i(TunnelService.TAG, "up: ${profile.type.id}")
        } catch (e: CancellationException) { throw e
        } catch (e: LinkFailed) { Log.w(TunnelService.TAG, "not up: ${profile.type.id}, ${e.why}"); throw e
        } catch (e: Exception) { throw other(e) } catch (e: LinkageError) { throw other(e) }
    }

    /** (the kind of thing it was, and not its words: what they quote may be of the profile) */
    private fun other(e: Throwable): LinkFailed {
        Log.w(TunnelService.TAG, "not up: ${e.javaClass.simpleName}")
        return LinkFailed(LinkFailed.Why.Other, e)
    }

    private suspend fun bringUp(ready: Ready) {
        val service = TunnelService.come(app) ?: throw LinkFailed(LinkFailed.Why.Other)
        val at = service.ends
        val tun = service.tun(ready.tun) ?: throw LinkFailed(LinkFailed.Why.NotAllowed)
        val core = if (ready.kind == Ready.OPENVPN) openVpn(ready, service, tun) else goCore(ready, service, tun)
        running = Up(core, service, at, io.launch { core.follow() })
    }

    private fun goCore(ready: Ready, service: TunnelService, tun: ParcelFileDescriptor): Core {
        // (the library's from here on, and closed by it whatever comes)
        val handle = Native.start(ready.kind, tun.detachFd(), ready.settings, service)
        if (handle < 0) { Log.w(TunnelService.TAG, "the tunnel didn't start: $handle"); throw LinkFailed(whyOf(handle)) }
        return object : Core {
            override fun stats(into: LongArray) = Native.stats(handle, into)
            override fun stop() = Native.stop(handle)
            override suspend fun follow() = tellOfNetworks(cuts = ready.kind == Native.XRAY) { Native.networkChanged(handle) }
        }
    }

    /** [tun]: the one that is there until the server has said what its own should be like. */
    private suspend fun openVpn(ready: Ready, service: TunnelService, tun: ParcelFileDescriptor): Core {
        val link = OpenVpnLink(ready.tun.apps, ready.patience, tun, keepOut = service::protect, make = { service.tun(it)?.detachFd() }, awake = SystemClock::uptimeMillis)
        val handle = try {
            fun start() = OpenVpnNative.start(ready.settings.encodeToByteArray(), link)
            var code = start()
            // (one that was told to stop while Android kept it waiting goes by itself, in its own time)
            var waited = 0L
            while (code == OpenVpnNative.BUSY && waited < BUSY_MS) { delay(BUSY_LOOK_MS); waited += BUSY_LOOK_MS; code = start() }
            if (code < 0) { Log.w(TunnelService.TAG, "the tunnel didn't start: $code"); throw openVpnFailed(code) }
            code
        } catch (e: Throwable) { tun.close(); throw e }
        return object : Core {
            override fun stats(into: LongArray) = link.stats(into) { OpenVpnNative.stats(handle, it) }
            override fun why() = link.over?.let { Log.w(TunnelService.TAG, "it ended: $it"); openVpnFailed(it) }
            override fun stop() = link.stop { OpenVpnNative.stop(handle) }
            override suspend fun follow() {
                coroutineScope {
                    launch { tellOfNetworks(cuts = true) { OpenVpnNative.reconnect(handle) } }
                    launch {
                        reconnectAfterSleep(asleep = { SystemClock.elapsedRealtime() - SystemClock.uptimeMillis() }, now = System::currentTimeMillis,
                            answered = { LongArray(3).also { OpenVpnNative.stats(handle, it) }[2] }) { Log.i(TunnelService.TAG, "after sleep: ${OpenVpnNative.reconnect(handle)}") }
                    }
                }
            }
        }
    }

    /**
     * Down, and the service gone with it. Android ends the service a moment later, and as it goes it ends whatever
     * tunnel there is then: one put up meanwhile would be that one.
     */
    override suspend fun down(): Unit = withContext(Dispatchers.IO) { turn.withLock { if (running != null) takeDown(app) } }

    override suspend fun stats(): LinkStats? = withContext(Dispatchers.IO) {
        val up = running?.takeIf { !it.over } ?: return@withContext null
        val figures = LongArray(3)
        val code = up.core.stats(figures)
        if (code == Native.ENDED) {
            // (asked first: taking it down ends the service too. Android ending it is a reason of its own, whatever the library makes of that)
            val why = if (up.over) null else up.core.why()
            turn.withLock { if (running === up) takeDown(app) }
            if (why != null) throw why
        }
        if (code == Native.ENDED || code == Native.NONE) return@withContext null
        LinkStats(figures[0], figures[1], figures[2], keptOn = says { up.service.isAlwaysOn }, blocks = says { up.service.isLockdownEnabled })
    }

    /** (Before Android 10 there's nothing to ask: it throws, and that's a no.) */
    private fun says(what: () -> Boolean): Boolean = try { what() } catch (_: Throwable) { false }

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

    /** The library a tunnel is in, with the number it has there. The codes are the library's; [Native]'s for what both have. */
    private interface Core {
        fun stats(into: LongArray): Int
        /** Why it ended by itself, where the library says that. */
        fun why(): LinkFailed? = null
        fun stop(): Int
        /** Tells the library what happens to the device, for as long as the tunnel is up. */
        suspend fun follow()
    }

    /** A tunnel that is up. [at]: what [TunnelService.ends] was when it was made. */
    private class Up(val core: Core, val service: TunnelService, val at: Int, val following: Job) {
        val over: Boolean get() = service.ends != at
    }

    companion object {
        /** How long OpenVPN's library may take to let go of a connection that was stopped before. */
        private const val BUSY_MS = 5_000L
        private const val BUSY_LOOK_MS = 100L

        // (the process has one of each library and one service, so also one of these, whoever makes this class)
        private val io = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        private val turn = Mutex()
        @Volatile private var running: Up? = null

        /** Under [turn], with something [running]. */
        private suspend fun takeDown(app: Context) {
            val up = running ?: return
            up.following.cancel()
            // (it waits for a word of another network that is under way)
            val code = up.core.stop()
            running = null
            Log.i(TunnelService.TAG, "down: $code")
            TunnelService.go(app)
        }

        /** The service was told that it's no longer the VPN, or is going: see [TunnelService.ends]. On the main thread. */
        internal fun over() { io.launch { turn.withLock { running?.takeIf { it.over }?.let { takeDown(it.service.applicationContext) } } } }

        /**
         * [started] is told when Android starts the VPN service by itself (Always-on VPN): the app has to put its tunnel up
         * then. To be said as the process starts, since Android may start it for just that.
         */
        fun onAlwaysOn(started: () -> Unit) { TunnelService.onAlwaysOn = started }
    }
}
