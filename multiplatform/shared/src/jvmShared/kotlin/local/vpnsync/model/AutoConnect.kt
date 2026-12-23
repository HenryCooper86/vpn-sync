package local.vpnsync.model

import local.vpnsync.tr

// Connect Automatically: when a device's WireGuard turns itself on (shared/AutoConnect.swift). The server makes a
// one-time setup page with a profile that says so (vpn-sub invite --auto); WireGuard's own app does it from then on.
// For iPhone, iPad and Mac; Android has its own switch for "always", which the same page explains.

object AutoConnect {
    enum class Mode {
        away, always, mobile;

        val title: String get() = when (this) {
            away -> tr("Away from home")
            always -> tr("Always")
            mobile -> tr("Mobile data only")
        }
        val about: String get() = when (this) {
            away -> tr("On mobile data and any Wi-Fi you don't trust")
            always -> tr("On every network, all day")
            mobile -> tr("Wi-Fi is left alone")
        }
    }

    /**
     * What a device can do: a Mac has no mobile data, and Android can't tell one Wi-Fi from another here.
     * Empty: not at all (a TV, a PC).
     */
    fun modes(kind: DeviceKind): List<Mode> = when (kind) {
        DeviceKind.iphone, DeviceKind.ipad, DeviceKind.phone, DeviceKind.tablet, DeviceKind.unknown -> Mode.entries
        DeviceKind.mac, DeviceKind.laptop -> listOf(Mode.away, Mode.always)
        DeviceKind.androidPhone -> listOf(Mode.always)
        DeviceKind.windows, DeviceKind.linux, DeviceKind.androidTV, DeviceKind.appleTV, DeviceKind.tv -> emptyList()
    }

    // MARK: Wi-Fi names

    const val wifiMax = 20
    /** A name as it's typed, without the spaces around it. */
    fun clean(name: String): String = name.trim()
    /** Why this can't be added, or null. (As the server checks it: 1 to 32 bytes; upper and lower case count.) */
    fun problem(name: String, list: List<String>): String? {
        val n = clean(name)
        if (n.isEmpty()) return null
        if (n.encodeToByteArray().size > 32 || n.any { it.code < 32 || it.code in 127..159 || it.code == 0x2028 || it.code == 0x2029 }) {
            return tr("That can't be the name of a Wi-Fi network.")
        }
        if (n in list) return tr("%@ is already in the list.", n)
        if (list.size >= wifiMax) return tr("That's as many as fit.")
        return null
    }

    /** Whether a link can be made. */
    fun ready(mode: Mode, wifi: List<String>): Boolean = mode != Mode.away || wifi.isNotEmpty()

    // MARK: a day with the device

    data class Stop(val place: String, val on: Boolean)

    /** Four places of a day and whether the VPN is on there: the first two trusted networks stand for home and the office. */
    fun day(mode: Mode, wifi: List<String>): List<Stop> {
        val home = mode == Mode.away && wifi.isNotEmpty()
        val office = mode == Mode.away && wifi.size > 1
        return listOf(
            Stop(tr("Home"), mode == Mode.always || mode == Mode.away && !home),
            Stop(tr("On the way"), true),
            Stop(tr("Office"), mode == Mode.always || mode == Mode.away && !office),
            Stop(tr("Café"), mode != Mode.mobile),
        )
    }

    fun note(who: String, kind: DeviceKind): String = when (kind) {
        DeviceKind.androidPhone -> tr("%@ needs the free WireGuard app. On Android the VPN then stays on everywhere: it can't tell one Wi-Fi from another here.", who)
        DeviceKind.mac, DeviceKind.laptop -> tr("%@ needs the free WireGuard app, then allows this once in System Settings. To change it later, send a new link.", who)
        else -> tr("%@ needs the free WireGuard app, then allows this once in Settings. To change it later, send a new link.", who)
    }

    // MARK: making the link

    const val hours = 24
    /** For `vpn-sub` on the server: its words, and what goes over stdin (the trusted names, one a line). */
    fun command(device: String, mode: Mode, wifi: List<String>): Pair<List<String>, ByteArray> =
        listOf("invite", device, "--hours", hours.toString(), "--auto", mode.name) to
            (if (mode == Mode.away) wifi.joinToString("") { it + "\n" }.encodeToByteArray() else ByteArray(0))
}
