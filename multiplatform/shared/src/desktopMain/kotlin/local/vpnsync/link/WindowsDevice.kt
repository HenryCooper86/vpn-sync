package local.vpnsync.link

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.vpnsync.platform.DesktopPlatform
import local.vpnsync.platform.Prefs
import local.vpnsync.platform.Secrets
import local.vpnsync.probe.DeviceNet
import local.vpnsync.ui.AppStore
import local.vpnsync.ui.link.WindowsBlockRow
import local.vpnsync.ui.link.thisDeviceRows

/** A Windows computer as a device of the person's servers: [ThisDevice] with [WindowsLink], and the block. */
class WindowsDevice(
    private val prefs: Prefs, private val secrets: Secrets, val engine: WindowsLink, private val scope: CoroutineScope,
    now: () -> Long = System::currentTimeMillis, private val io: CoroutineContext = Dispatchers.IO,
) {
    /** Block the internet without the VPN. */
    var block: Boolean by mutableStateOf(prefs.bool(BLOCK) == true); private set

    val device: ThisDevice = ThisDevice(prefs, secrets, engine, scope, now, options = { LinkOptions(block = block, atStart = device.atStart) }, io = io)

    /** Stop Using was asked for, and what was installed goes once everything is down. */
    private var removing = false

    init {
        device.warning = { if (!device.on && device.chosen != null && device.note != LinkNote.Failed) engine.installNote() else null }
        device.beforeStopping = { engine.down(); removing = true }
        device.endLeftOver = { engine.down() }
        // (also when the last profile went with its server or its device: then nothing is asked)
        device.whenStopped = {
            val remove = removing
            removing = false
            scope.launch {
                try {
                    device.settled()
                    if (remove) engine.remove()
                    // (a block that stays is for the card's Disconnect)
                    else if (engine.startsByItself() && !engine.blocked()) engine.down()
                } catch (e: CancellationException) { throw e } catch (_: Exception) {}
            }
        }
    }

    fun block(yes: Boolean) {
        val was = block
        val live = device.on && device.fetching == null
        keepBlock(yes)
        val n = ++switched
        device.optionsChanged()
        // (connected, the switch says what is in force: it goes back when the tunnel wasn't put up anew with it)
        if (live) scope.launch {
            device.settled()
            if (n != switched) return@launch
            val real = engine.status?.takeIf { it.there && it.block != "pending" }?.blocks
            if (if (real != null) real != yes else !device.on) keepBlock(real ?: was)
        }
    }

    private var switched = 0
    private fun keepBlock(yes: Boolean) { block = yes; prefs.setBool(BLOCK, yes) }

    /** Whether a VPN carries this computer's traffic: its own, or another one the way out goes through. */
    fun vpnOn(net: DeviceNet): Boolean = engine.probesInside() || net.side("1.1.1.1") == local.vpnsync.model.Protection.Resolver.Side.inside

    /**
     * Shows a tunnel or block that is there without this app having put it up: from when the computer started, or from
     * before the app was closed. Which profile it is, by the server's key. One that no profile here goes with gets a card of
     * its own, with Disconnect.
     */
    suspend fun look() {
        if (device.on) { device.leftOver = null; return }
        if (!device.atRest) return
        val status = engine.look() ?: return
        if (device.on || !device.atRest) return
        if (!status.there) { device.leftOver = null; return }
        val confs = device.profiles.toList().map { e -> e to withContext(io) { try { secrets.get("this.${e.server}") } catch (_: Exception) { null } } }
        val match = confs.firstOrNull { (_, conf) ->
            status.peer.isNotEmpty() && conf?.lineSequence()?.any { it.substringBefore('=').trim().equals("PublicKey", ignoreCase = true) && it.substringAfter('=').trim() == status.peer } == true
        }?.first
        // (the block alone names no server, and a profile that can't be read just now may be the one)
        val of = match ?: device.chosen?.takeIf { status.peer.isEmpty() || confs.any { it.second == null } }
        if (device.on || !device.atRest) return
        if (of == null) { device.leftOver = status.mayBlock; return }
        device.leftOver = null
        // (what blocks now is put up again with it, also if the settings were lost)
        if (status.blocks) keepBlock(true)
        device.adopt(of, status.since)
    }

    /** At the app's start: what is there is shown; with nothing there, it connects only if the computer was to and didn't. */
    suspend fun resume() {
        engine.look()
        if (engine.there()) look() else device.connectAgain(started = true)
    }

    companion object {
        private const val BLOCK = "this.block"
        const val LOOK_MS = 5_000L

        /** Makes it for this computer and hands it to the app. Called once, on the main thread. */
        fun start(platform: DesktopPlatform) {
            val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
            val windows = WindowsDevice(platform.prefs, platform.secrets, WindowsLink(WindowsTunnel()), scope)
            thisDeviceRows = listOf({ _, _ -> WindowsBlockRow(windows) })
            AppStore.vpnOn = { windows.vpnOn(platform.deviceNet) }
            AppStore.thisDevice = windows.device
            scope.launch {
                windows.resume()
                // (the computer may still be connecting by itself, or a command line did something)
                while (true) { delay(LOOK_MS); windows.look() }
            }
        }
    }
}
