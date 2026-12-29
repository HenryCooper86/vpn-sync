// Connect away from Wi-Fi you trust on a Linux computer. The helper does it, told by NetworkManager, also with the app closed;
// here is what was chosen, and what follows at once when the choice changes.
package local.vpnsync.link

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json
import local.vpnsync.platform.Prefs
import local.vpnsync.tr

/** `this.away*` in the settings. Called on the main thread. */
class LinuxAway(
    private val prefs: Prefs, private val engine: LinuxLink, private val device: ThisDevice, private val scope: CoroutineScope,
    private val options: () -> LinkOptions, private val profile: suspend (LinkEntry) -> String?,
) {
    var enabled: Boolean by mutableStateOf(prefs.bool(ON) ?: false); private set
    /** In hex, as NetworkManager gives them: [title] is for the eyes. */
    var names: List<String> by mutableStateOf(read()); private set
    var here: Here? by mutableStateOf(null); private set
    /** Without NetworkManager there's nobody to say that the network is another: the row isn't shown. */
    var possible: Boolean by mutableStateOf(engine.networkManager()); private set
    /** What went wrong with the last change. */
    var problem: String? by mutableStateOf(null); private set
    /** The helper hasn't been at work for a while though it should: it was removed and put back, or NetworkManager doesn't tell it. */
    var idle: Boolean by mutableStateOf(false); private set
    private var looks = 0

    /** (One change at a time, in the order they were made.) */
    private val one = Mutex()

    fun enable(yes: Boolean) = change { set(yes, names) }
    fun trust(name: String) = change { if (name !in names) set(true, (names + name).sortedBy(::title)) }
    fun forget(name: String) = change { set(true, names - name) }

    /** Looks at which network this is: while the row is on the screen. */
    suspend fun look() {
        if (!engine.allowed()) { possible = engine.networkManager(); return }          // (not installed yet: Connect or the switch does that)
        val h = engine.here()
        here = h; possible = h != null
        looks = if (enabled && h != null && h.net != Net.None && !h.atWork) looks + 1 else 0
        idle = looks >= IDLE_LOOKS
    }

    private fun change(what: suspend () -> Unit) {
        scope.launch { one.withLock { attempt(what) } }
    }

    private suspend fun attempt(what: suspend () -> Unit) {
        problem = null
        try { what() } catch (e: LinkFailed) { problem = e.sentence }          // (none when the password window was closed)
    }

    private suspend fun set(yes: Boolean, list: List<String>) {
        if (yes) {
            val e = device.chosen ?: return
            if (!engine.allowed() && !engine.ask()) return
            val conf = profile(e) ?: throw LinkFailed(LinkFailed.Why.Other, sentence = tr("This profile can't be read any more. Get its profile again."))
            engine.trust(list, conf, options())
        } else if (enabled) engine.trustNothing()
        enabled = yes; prefs.setBool(ON, yes)
        names = list; prefs.setString(NAMES, Json.encodeToString(LIST, list))
        looks = 0; idle = false
        if (yes) act()
    }

    /** The choice is another: this network is looked at anew, as the helper does when the network is another. */
    private suspend fun act() {
        look()
        val h = here ?: return
        when (awayDecision(h.net, names, options().block, !device.on && h.anotherVpn)) {
            AwayDo.Connect -> device.connectAway()
            AwayDo.Disconnect -> if (device.on) device.disconnect()
            AwayDo.Nothing -> {}
        }
    }

    /** What the helper connects with by itself is what the app would: told when that is another, and nothing is up (else `up` tells it). */
    fun keepInStep() {
        // (whether it's on is asked in its turn: while it's being switched on it isn't yet, and what the helper is getting
        // then is what was chosen before)
        scope.launch {
            one.withLock {
                if (!enabled) return@withLock          // (and what a switching on said went wrong stays said)
                attempt {
                    device.settled()
                    val e = device.chosen
                    if (!enabled || device.on || e == null) return@attempt
                    val conf = profile(e) ?: return@attempt
                    if (engine.outdated(conf, options())) engine.trust(names, conf, options())
                }
            }
        }
    }

    /** The helper's `remove` took the trusted Wi-Fi with it: the switch is off, nothing to run. */
    suspend fun removed() = one.withLock { enabled = false; prefs.setBool(ON, false); looks = 0; idle = false }

    /** With Stop Using the VPN on This Computer. */
    suspend fun off() = one.withLock { if (enabled) set(false, names) }

    private fun read(): List<String> = try { Json.decodeFromString(LIST, prefs.string(NAMES) ?: "[]").filter(HEX::matches) } catch (_: IllegalArgumentException) { emptyList() }

    companion object {
        private const val ON = "this.away"
        private const val NAMES = "this.away.names"
        private val LIST = ListSerializer(String.serializer())
        private val HEX = Regex("([0-9a-f]{2}){1,32}")
        const val LOOK_MS = 5_000L
        private const val IDLE_LOOKS = 6

        /** A name as it's shown: what isn't text in it, or would break the line, is a mark. */
        fun title(hex: String): String =
            hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray().decodeToString().map { if (it.isISOControl() || it.category == CharCategory.FORMAT) '\uFFFD' else it }.joinToString("")
    }
}
