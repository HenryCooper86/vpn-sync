package local.vpnsync.link

import android.content.Context
import android.content.pm.PackageManager
import android.net.VpnService
import com.wireguard.android.backend.BackendException
import com.wireguard.android.backend.GoBackend
import com.wireguard.android.backend.Tunnel
import com.wireguard.config.Config
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import local.vpnsync.platform.ActivityBridge

/** WireGuard through its own library, for the phone and the TV: one tunnel, in user space. (What blocks is Android itself: LinkOptions.block is nothing here.) */
class WireGuardTunnel(private val app: Context, private val bridge: ActivityBridge) : LinkEngine {
    private val backend by lazy { GoBackend(app) }
    private val tunnel = object : Tunnel {
        override fun getName() = "vpnsync"
        override fun onStateChange(newState: Tunnel.State) {}
    }

    /** (When Android's answer is yes, another app that is the VPN stops being it at that moment: only asked when connecting comes next.) */
    override fun allowed(): Boolean = try { VpnService.prepare(app) == null } catch (_: Exception) { false }

    override suspend fun ask(): Boolean {
        val question = try { VpnService.prepare(app) } catch (_: Exception) { return false } ?: return true
        bridge.result(question)
        return allowed()
    }

    override suspend fun up(profile: String, options: LinkOptions): Unit = withContext(Dispatchers.IO) {
        try {
            val c = Config.parse(LinkProfile.withApps(profile, options, ::installed).byteInputStream())
            // (the library takes down what is up before it looks up the name; the name found here it keeps for a minute)
            if (c.peers.any { p -> p.endpoint.isPresent && !p.endpoint.get().resolved.isPresent }) throw LinkFailed(LinkFailed.Why.NoName)
            backend.setState(tunnel, Tunnel.State.UP, c)
        } catch (e: CancellationException) { throw e
        } catch (e: LinkFailed) { throw e
        } catch (e: BackendException) {
            throw LinkFailed(when (e.reason) {
                BackendException.Reason.VPN_NOT_AUTHORIZED -> LinkFailed.Why.NotAllowed
                BackendException.Reason.DNS_RESOLUTION_FAILURE -> LinkFailed.Why.NoName
                else -> LinkFailed.Why.Other
            }, e)
        } catch (e: Exception) { throw LinkFailed(LinkFailed.Why.Other, e) }
    }

    override suspend fun down(): Unit = withContext(Dispatchers.IO) { backend.setState(tunnel, Tunnel.State.DOWN, null) }

    override suspend fun stats(): LinkStats? = withContext(Dispatchers.IO) {
        if (backend.getState(tunnel) != Tunnel.State.UP) return@withContext null
        val s = backend.getStatistics(tunnel)
        LinkStats(s.totalRx(), s.totalTx(), s.peers().maxOfOrNull { s.peer(it)?.latestHandshakeEpochMillis() ?: 0 } ?: 0)
    }

    private fun installed(name: String): Boolean = try { app.packageManager.getApplicationInfo(name, 0); true } catch (_: PackageManager.NameNotFoundException) { false }
}
