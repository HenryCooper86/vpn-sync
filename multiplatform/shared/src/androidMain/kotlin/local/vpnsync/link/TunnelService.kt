package local.vpnsync.link

import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.system.OsConstants
import android.util.Log
import java.net.InetAddress
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The app's VPN service, for every type: what Android lets make a tun and keep sockets out of it, and what it starts for its
 * Always-on VPN. It knows nothing of the tunnel itself ([AndroidTunnel]), only when it may no longer be. It isn't in the
 * foreground: the apps have a service of their own for that, with the notification.
 *
 * The tun's settings, and how a start by Android is told from one of the app's, follow GoBackend.java of WireGuard for
 * Android (tunnel/src/main/java/com/wireguard/android/backend), written anew in Kotlin and changed. That file is
 * Copyright © 2017-2025 WireGuard LLC. All Rights Reserved. SPDX-License-Identifier: Apache-2.0 (the licence's text:
 * androidtunnel/LICENSES.txt).
 */
internal class TunnelService : VpnService(), Place {
    /**
     * How often the VPN was taken from this service, by another VPN app or in Android's settings, or the service ended. A
     * tunnel made at another number than now is over. (Counted, and not a yes or no: Android can start the same service again
     * after it. Android may say both at once, on two threads: that they count as one then does no harm.)
     */
    @Volatile override var ends = 0; private set

    override fun onCreate() { super.onCreate(); here.value = Here(this, 0) }

    /**
     * A start of the app's own has a number it gave out ([come]). Any other is Android's: for Always-on VPN, or because it
     * had ended the app (then there's no intent, or one with a number of the app before this).
     */
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val number = intent?.getLongExtra(NUMBER, 0) ?: 0
        val ours = number in first..asked.get()
        here.value = Here(this, if (ours) number else here.value?.number ?: 0)
        if (!ours) {
            Log.i(TAG, "started by Android")
            onAlwaysOn?.invoke()
        }
        return super.onStartCommand(intent, flags, startId)
    }

    override fun onRevoke() { Log.i(TAG, "the VPN was taken away"); over(); super.onRevoke() }

    override fun onDestroy() {
        over()
        here.update { if (it?.service === this) null else it }
        super.onDestroy()
    }

    /** (it may be on the main thread, so the taking down is left to others) */
    private fun over() { ends++; AndroidTunnel.over() }

    override val keptOn: Boolean get() = says { isAlwaysOn }
    override val blocks: Boolean get() = says { isLockdownEnabled }
    /** (Before Android 10 there's nothing to ask: it throws, and that's a no.) */
    private fun says(what: () -> Boolean): Boolean = try { what() } catch (_: Throwable) { false }

    override fun tun(spec: TunSpec, still: () -> Boolean): OwnTun? = makeTun(spec, still, Android())

    /** What [makeTun] says, to Android. */
    private inner class Android : TunBuilder {
        private val b = Builder().setSession("vpnsync")
        override fun leaveOut(app: String) { b.addDisallowedApplication(app) }
        override fun letIn(app: String) { b.addAllowedApplication(app) }
        override fun address(it: TunSpec.Net) { b.addAddress(it.address, it.prefix) }
        override fun route(it: TunSpec.Net) { b.addRoute(it.address, it.prefix) }
        override fun dns(it: InetAddress) { b.addDnsServer(it) }
        override fun search(it: String) { b.addSearchDomain(it) }
        override fun bothBesides() { b.allowFamily(OsConstants.AF_INET); b.allowFamily(OsConstants.AF_INET6) }
        override fun mtu(it: Int) { b.setMtu(it) }
        override fun unmetered() { if (Build.VERSION.SDK_INT >= 29) b.setMetered(false) }
        override fun overAnyNetwork() { b.setUnderlyingNetworks(null) }
        override fun blocking() { b.setBlocking(true) }
        override fun establish(): OwnTun? = b.establish()?.let(::Mine)
    }

    private class Mine(private val it: ParcelFileDescriptor) : OwnTun {
        override fun detach() = it.detachFd()
        override fun again() = Mine(it.dup())
        override fun close() = it.close()
    }

    private class Here(val service: TunnelService, val number: Long)

    companion object {
        internal const val TAG = "VPNSyncTunnel"
        private const val NUMBER = "number"
        private const val COMES_MS = 5_000L
        private const val GOES_MS = 3_000L

        /** Told, on the main thread, when Android starts the service by itself. */
        internal var onAlwaysOn: (() -> Unit)? = null

        /** The service while there is one, and the last of the app's starts that reached it. */
        private val here = MutableStateFlow<Here?>(null)

        // (not from 1: a start that Android hands on after it ended the app has a number from then)
        private val first = SystemClock.elapsedRealtimeNanos()
        private val asked = AtomicLong(first)

        /**
         * The service, started. Not just any that is there: one that is on its way out still is, for a moment. The one that
         * gets this very start is Android's present one, and stays until it's told to go. null: it didn't come. Throws an
         * IllegalStateException when Android doesn't let this app start services now.
         */
        internal suspend fun come(app: Context): TunnelService? {
            val number = asked.incrementAndGet()
            app.startService(Intent(app, TunnelService::class.java).putExtra(NUMBER, number))
            return withTimeoutOrNull(COMES_MS) { here.first { it != null && it.number >= number }?.service }
        }

        /** Tells it to go, also one that is only coming, and waits until it's gone: Android keeps it for as long as there is the tun, and a moment more. */
        internal suspend fun go(app: Context) {
            app.stopService(Intent(app, TunnelService::class.java))
            val was = here.value?.service ?: return
            withTimeoutOrNull(GOES_MS) { here.first { it?.service !== was } }
            if (here.value?.service === was) Log.w(TAG, "the service is still there")
        }
    }
}
