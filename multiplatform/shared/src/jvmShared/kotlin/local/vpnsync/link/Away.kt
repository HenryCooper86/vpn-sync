// Connect away from Wi-Fi you trust: what was chosen, and what it does when the phone's network is another. The platform
// says which network there is (seen); everything here is called on the main thread. On a Linux computer the helper does it,
// also with the app closed (LinuxAway): only Net and the decision are shared with it.
package local.vpnsync.link

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json
import local.vpnsync.platform.Prefs
import local.vpnsync.tr

/** The network under any VPN. */
sealed interface Net {
    /** [name] null: the system doesn't give it. */
    data class Wifi(val name: String?) : Net
    /** Mobile data, or a cable. */
    data object Other : Net
    data object None : Net
}

/** One of the networks under any VPN, as the system tells it. [validated]: the system has found internet through it. */
data class Under(val wifi: Boolean, val validated: Boolean, val name: String? = null)

/**
 * Which of [all] the phone is on. A Wi-Fi without internet (a router that lost its line) beside another network isn't it:
 * Android takes what goes out over the other one, so a trusted Wi-Fi's name says nothing about it then.
 */
fun netUnder(all: Collection<Under>): Net {
    val another = all.any { !it.wifi }
    val wifi = all.firstOrNull { it.wifi && it.validated } ?: all.firstOrNull { it.wifi && !another }
    return when {
        wifi != null -> Net.Wifi(wifi.name)
        another -> Net.Other
        else -> Net.None
    }
}

enum class AwayDo { Connect, Disconnect, Nothing }

/**
 * What to do on [net]. [keptOn]: the VPN stays on trusted Wi-Fi too (Android's Always-on VPN, a Linux computer's block).
 * A Wi-Fi whose name isn't known isn't one that is trusted. What Android keeps on stays, and another VPN app isn't pushed out.
 */
fun awayDecision(net: Net, trusted: Collection<String>, keptOn: Boolean, anotherVpn: Boolean): AwayDo = when {
    net == Net.None -> AwayDo.Nothing
    net is Net.Wifi && net.name != null && net.name in trusted -> if (keptOn) AwayDo.Nothing else AwayDo.Disconnect
    anotherVpn -> AwayDo.Nothing
    else -> AwayDo.Connect
}

/** `this.away*` in the settings. */
class Away(
    private val prefs: Prefs, private val device: () -> ThisDevice,
    /** Whether the system still lets this app be a VPN. Asking it must not take the VPN from another app. */
    private val allowed: () -> Boolean = { true },
    private val anotherVpn: () -> Boolean = { false },
) {
    var enabled: Boolean by mutableStateOf(prefs.bool(ON) ?: false); private set
    var names: List<String> by mutableStateOf(read()); private set
    var net: Net by mutableStateOf<Net>(Net.None); private set
    /** The system no longer lets this app be a VPN (the person had it forgotten): until Connect asks again, it connects nowhere. */
    private var refused by mutableStateOf(false)

    /**
     * The network it has done its part for. It acts once on each: a person who presses Connect or Disconnect there has the
     * last word until the network is another.
     */
    private var done: String? = null

    /** Switched on or off: the network from before is forgotten (it may be another by now); it acts when it hears which this is. */
    fun enable(yes: Boolean) { enabled = yes; prefs.setBool(ON, yes); done = null; net = Net.None; look() }
    fun trust(name: String) { if (name !in names) keep(names + name) }
    fun forget(name: String) { keep(names - name) }

    fun seen(net: Net) { this.net = net; look() }

    /** Acts on the network there is, if it hasn't yet: also asked when the connection has come up, or gone. */
    fun look() {
        val was = refused
        refused = enabled && !allowed()
        if (!enabled) return
        val t = device()
        if (t.chosen == null) return
        val key = when (val n = net) { is Net.Wifi -> "wifi:" + n.name.orEmpty(); Net.Other -> "other"; Net.None -> return }
        // (given back, and not by a press of Connect: it does its part here after all)
        if (was && !refused && !t.on) done = null
        // (a press of Connect that gives it back has the last word on this network, as any press)
        if (refused) { done = key; return }
        if (key == done) return
        when (awayDecision(net, names, t.keptOn, !t.on && anotherVpn())) {
            AwayDo.Connect -> t.connectAway()
            AwayDo.Disconnect -> {
                // (on its way up it isn't known yet whether Android keeps it on: looked at again when it's there)
                if (t.link == LinkState.Connecting) return
                if (t.on) t.disconnect()
            }
            AwayDo.Nothing -> {}
        }
        done = key
    }

    /** What to say while the system doesn't let it: on the card, under the switch and in the notification. */
    fun warning(): String? =
        if (refused && !device().on) tr("Android no longer lets VPN Sync be a VPN, so it doesn't connect by itself. Press Connect and say yes to Android's question.") else null

    /** What the notification says while it only watches; null when it doesn't. */
    fun notice(): LinkNotice? {
        if (!enabled || device().chosen == null) return null
        val n = net
        return LinkNotice(tr("Not connected"), warning() ?: if (n is Net.Wifi && n.name in names) tr("On a Wi-Fi you trust.") else tr("VPN Sync connects away from Wi-Fi you trust."))
    }

    private fun keep(list: List<String>) {
        names = list.sorted(); prefs.setString(NAMES, Json.encodeToString(LIST, names))
        done = null; look()
    }

    private fun read(): List<String> = try { Json.decodeFromString(LIST, prefs.string(NAMES) ?: "[]") } catch (_: IllegalArgumentException) { emptyList() }

    private companion object {
        const val ON = "this.away"
        const val NAMES = "this.away.names"
        val LIST = ListSerializer(String.serializer())
    }
}
