package local.vpnsync.tvapp

import android.content.Context
import android.net.VpnService
import com.wireguard.android.backend.BackendException
import com.wireguard.android.backend.GoBackend
import com.wireguard.android.backend.Tunnel
import com.wireguard.config.BadConfigException
import com.wireguard.config.Config
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import local.vpnsync.platform.ActivityBridge
import local.vpnsync.tv.TvStats
import local.vpnsync.tv.TvTunnel
import local.vpnsync.tv.TvTunnelFailed

/** WireGuard through its own library: one tunnel, in user space. */
class WireGuardTunnel(private val app: Context, private val bridge: ActivityBridge) : TvTunnel {
    private val backend by lazy { GoBackend(app) }
    private val tunnel = object : Tunnel {
        override fun getName() = "vpnsync"
        override fun onStateChange(newState: Tunnel.State) {}
    }

    override fun allowed(): Boolean = try { VpnService.prepare(app) == null } catch (_: Exception) { false }

    override suspend fun ask(): Boolean {
        val question = try { VpnService.prepare(app) } catch (_: Exception) { return false } ?: return true
        bridge.result(question)
        return allowed()
    }

    override suspend fun up(conf: String): Unit = withContext(Dispatchers.IO) {
        try {
            val c = Config.parse(conf.byteInputStream())
            // (the library takes down what is up before it looks up the name; the name found here it keeps for a minute)
            if (c.peers.any { p -> p.endpoint.isPresent && !p.endpoint.get().resolved.isPresent }) throw TvTunnelFailed(TvTunnelFailed.Why.NoName)
            backend.setState(tunnel, Tunnel.State.UP, c)
        } catch (e: CancellationException) { throw e
        } catch (e: TvTunnelFailed) { throw e
        } catch (e: BackendException) {
            throw TvTunnelFailed(when (e.reason) {
                BackendException.Reason.VPN_NOT_AUTHORIZED -> TvTunnelFailed.Why.NotAllowed
                BackendException.Reason.DNS_RESOLUTION_FAILURE -> TvTunnelFailed.Why.NoName
                else -> TvTunnelFailed.Why.Other
            }, e)
        } catch (e: BadConfigException) { throw TvTunnelFailed(TvTunnelFailed.Why.Other, e)
        } catch (e: Exception) { throw TvTunnelFailed(TvTunnelFailed.Why.Other, e) }
    }

    override suspend fun down(): Unit = withContext(Dispatchers.IO) { backend.setState(tunnel, Tunnel.State.DOWN, null) }

    override suspend fun stats(): TvStats? = withContext(Dispatchers.IO) {
        if (backend.getState(tunnel) != Tunnel.State.UP) return@withContext null
        val s = backend.getStatistics(tunnel)
        TvStats(s.totalRx(), s.totalTx(), s.peers().maxOfOrNull { s.peer(it)?.latestHandshakeEpochMillis() ?: 0 } ?: 0)
    }
}
