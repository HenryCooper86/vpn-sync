// What is decided and said about the connection while no screen of the app is open: after the device started, and on
// Android's notification and quick-settings tile. The phone's own code (androidApp) only asks here.
package local.vpnsync.link

import java.time.Instant
import local.vpnsync.model.formatBytes
import local.vpnsync.model.formatRate
import local.vpnsync.model.sentences
import local.vpnsync.model.shortTime
import local.vpnsync.platform.Prefs
import local.vpnsync.tr

/**
 * Whether the device itself has started since this was last asked, by Android's [count] of its starts, kept under [key].
 * BOOT_COMPLETED also comes when nothing has started (an app that was stopped and is opened again), and the app may be opened
 * before it comes. Not known, right after the first install or an update from a version that didn't keep it: no.
 */
fun startedSince(prefs: Prefs, key: String, count: Int): Boolean {
    val before = prefs.string(key)
    val now = count.toString()
    if (before != now) prefs.setString(key, now)
    return before != null && before != now
}

/** What pressing the tile does. */
enum class TilePress { Connect, Disconnect, /** There's something to do in the app first: to set it up, or Android's question, which only a screen can ask. */ Open }

/** [allowed] is only asked when connecting comes next: asking Android takes the VPN from another app that has it. */
fun ThisDevice.tilePress(allowed: () -> Boolean): TilePress = when {
    // (Android would only bring it back: the app says where it's turned off)
    on && keptOn -> TilePress.Open
    on -> TilePress.Disconnect
    chosen == null || !allowed() -> TilePress.Open
    else -> TilePress.Connect
}

/** The small line under the tile's name. */
fun ThisDevice.tileLine(): String = when (link) {
    LinkState.Connected -> chosen?.server ?: tr("Connected")
    LinkState.Connecting -> tr("Connecting…")
    LinkState.NoAnswer -> tr("No Answer")
    LinkState.Off -> if (chosen == null) tr("Set Up…") else tr("Not connected")
}

data class LinkNotice(
    val title: String, val text: String?,
    /** Since when it's connected, for the clock that runs in the notification; null when it isn't. */
    val since: Long? = null,
    /** What it says pulled down; null: [text]. */
    val more: String? = null,
)

/**
 * What a phone's notification says while it's to be connected; null when it isn't. Without [figures] it's what is news at once:
 * the figures change every second, and aren't even looked at then. [clock] writes a time of day, as the phone does.
 */
fun ThisDevice.phoneNotice(figures: Boolean = true, clock: (Long) -> String = { shortTime(Instant.ofEpochMilli(it)) }): LinkNotice? {
    val server = chosen?.server ?: return null
    return when (link) {
        LinkState.Off -> null
        LinkState.Connecting -> LinkNotice(tr("Connecting…"), tr("Asking %@…", server))
        LinkState.Connected -> connectedNotice(server, figures, clock)
        LinkState.NoAnswer -> LinkNotice(tr("No Answer"), overNotice() ?:
            if (keptOn) tr("%@ isn't answering. Until it does, this phone has no internet. To get out, turn off Always-on VPN in VPN settings.", server)
            else tr("%@ isn't answering. Until it does, or you disconnect, this phone has no internet.", server))
    }
}

/** What a phone says of a connection that is over for good and lets nothing out ([LinkStats.over]): why, and what that means. null when it isn't one. */
fun ThisDevice.overNotice(): String? {
    if (stats?.over == null) return null
    return sentences(detail.orEmpty(), if (keptOn) tr("Until it's connected again, this phone has no internet. To get out, turn off Always-on VPN in VPN settings.")
        else tr("Until it's connected again, or you disconnect, this phone has no internet."))
}

private fun ThisDevice.connectedNotice(server: String, figures: Boolean, clock: (Long) -> String): LinkNotice {
    val title = tr("Connected through %@", server)
    val s = (if (figures) stats else null) ?: return LinkNotice(title, null, since)
    val received = formatBytes(s.received)
    val sent = formatBytes(s.sent)
    val v = speed
    val lines = listOfNotNull(
        if (v == null) tr("Received %@", received) else tr("Received %@, %@ now", received, formatRate(v.received)),
        if (v == null) tr("Sent %@", sent) else tr("Sent %@, %@ now", sent, formatRate(v.sent)),
        chosen?.let { tr("This phone is %@", it.device) },
        chosen?.let { use(it) }?.takeIf { it != LinkType.WireGuard }?.let { tr("With %@", it.shown) },
        since?.let { tr("Connected since %@", clock(it)) },
    )
    return LinkNotice(title, "↓ $received  ↑ $sent", since, lines.joinToString("\n"))
}
