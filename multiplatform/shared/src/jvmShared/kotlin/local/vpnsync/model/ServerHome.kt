package local.vpnsync.model

import java.net.Inet4Address
import java.net.NetworkInterface
import local.vpnsync.tr

// Reach Home: what a server says about the home that's connected to it (vpn-home; shared/ServerHome.swift):
// "HOME <off|waiting|on|lost> <linux|mac|router|-> <its name|-> <network|-> <last heard of> <problem|->",
// "HOMEWHO <device|@person>" and "HOMEDEV <address there> <kind> <name> <what it calls itself|-> <address here> <on|off>".

data class ServerHome(
    val state: State = State.off,
    val way: Way? = null,
    val host: String? = null,
    val network: String? = null,
    val problem: String? = null,
    /** Devices, and people with an @ before their name. */
    val who: List<String> = emptyList(),
    val things: List<Thing> = emptyList(),
) {
    enum class State { off, waiting, on, lost }

    /** What at home calls the server. A Mac is set up in VPN Sync on that Mac, not here. */
    enum class Way {
        linux, router, mac;

        val title: String get() = when (this) {
            linux -> tr("Raspberry Pi or Linux")
            router -> tr("Your router")
            mac -> tr("A Mac")
        }
        val about: String get() = when (this) {
            linux -> tr("Any small computer that stays on")
            router -> tr("If it has WireGuard")
            mac -> tr("Set up in VPN Sync on that Mac")
        }
        val icon: String get() = when (this) { linux -> "cpu"; router -> "router"; mac -> "laptop" }
    }

    enum class Kind {
        files, printer, camera, media, smart, computer, web, router;

        val title: String get() = when (this) {
            files -> tr("Files")
            printer -> tr("Printer")
            camera -> tr("Camera")
            media -> tr("Films and music")
            smart -> tr("Smart home")
            computer -> tr("Computer")
            web -> tr("Web page")
            router -> tr("Router")
        }
        val icon: String get() = when (this) {
            files -> "hard-drive"
            printer -> "printer"
            camera -> "camera"
            media -> "film"
            smart -> "lightbulb"
            computer -> "monitor"
            web -> "globe"
            router -> "router"
        }
    }

    data class Thing(
        val address: String,
        val kind: Kind,
        val name: String,
        /** What it calls itself on its own network. */
        val called: String?,
        /** Where the VPN's devices reach it. */
        val here: String,
        val on: Boolean,
    ) {
        val domain: String get() = "$name.home"

        /** What it opens with: a web page, or a shared folder. null: an app has to do it (a printer). */
        val url: String? get() = if (!nameRule.matches(name)) null else when (kind) {
            Kind.files -> "smb://$domain"
            Kind.computer, Kind.printer -> null
            else -> "http://$domain"
        }

        /** What a phone's list calls it: "family-files" is "Family files"; else as it calls itself, or what kind it is. */
        val label: String get() = called?.let { c -> if (plainName.matches(c)) c.replace('-', ' ').replaceFirstChar { it.uppercase() } else c } ?: kind.title
    }

    val shared: Int get() = things.count { it.on }
    val homeName: String get() = host ?: way?.title ?: tr("Home")

    fun with(address: String, on: Boolean): ServerHome = copy(things = things.map { if (it.address == address) it.copy(on = on) else it })

    /** The devices those are, of the ones there are: a person's all count. */
    fun devices(all: List<String>, person: (String) -> String?): List<String> =
        all.filter { d -> d in who || person(d)?.let { "@$it" in who } == true }

    fun whoText(count: Int): String = when (count) {
        0 -> if (who.isEmpty()) tr("Nobody yet. Choose who can.") else tr("Nobody yet: who you chose has no device here.")
        1 -> tr("1 device. Everyone else sees nothing of your home.")
        else -> tr("%lld devices. Everyone else sees nothing of your home.", count)
    }

    val headline: String get() = when (state) {
        State.off -> tr("No home yet")
        State.waiting -> tr("Waiting for home to connect")
        State.on -> tr("Home is connected")
        State.lost -> tr("Home isn't connected")
    }

    fun problemText(server: String): String? {
        if (state == State.lost) return tr("%@ hasn't answered for a few minutes. Is it on, and online?", homeName)
        val p = problem ?: return null
        if (p.startsWith("its rules aren't in the firewall")) return tr("Its firewall rules are missing; the server puts them back within a minute.")
        if (p.startsWith("the .home names aren't answered")) return tr("The .home names don't work right now. %@ starts them again by itself.", server)
        return p
    }

    companion object {
        private val nameRule = Regex("""[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?""")
        private val plainName = Regex("""[a-z0-9]+(-[a-z0-9]+)*""")
        private val addressRule = Regex("""\d{1,3}(\.\d{1,3}){3}""")
        private val deviceRule = Regex("""[A-Za-z0-9_-]{1,15}""")
        private val networkRule = Regex("""(10|172|192)(\.\d{1,3}){3}/(2[2-9])""")

        fun isNetwork(s: String): Boolean = networkRule.matches(s)
        /** A device the server can let in: the names it takes for devices. */
        fun isDevice(s: String): Boolean = deviceRule.matches(s)

        /** The server's refusals, in the app's language; null: something else. */
        fun refusal(out: String): String? = when {
            "home isn't connected now" in out -> tr("Home isn't connected right now, so nothing could be looked up there.")
            "home's network isn't known yet" in out -> tr("The computer at home hasn't said what its network is yet. Try again in a minute.")
            "another one's name" in out -> tr("Something else at home has that name.")
            "not a home network" in out -> tr("That isn't a home network. It looks like 192.168.1.0/24.")
            "no WireGuard of its own" in out -> tr("This server's system can't do it: it has no WireGuard of its own.")
            else -> null
        }

        /** The command or settings in the answer to "setup" and "code": all but the lines above. They hold home's key. */
        fun code(out: String): String =
            out.split("\n").filter { l -> listOf("HOME\t", "HOMEWHO\t", "HOMEDEV\t", "  ", "vpn-sync").none { l.startsWith(it) } }
                .joinToString("\n").trim()

        /** A name as the server takes it: "Family Files" is family-files; null when nothing is left of it. */
        fun name(typed: String): String? {
            var s = typed.lowercase().trim().removeSuffix(".home")
            s = s.map { if (it in 'a'..'z' || it in '0'..'9') it else '-' }.joinToString("").take(32)
            while ("--" in s) s = s.replace("--", "-")
            return s.trim('-').ifEmpty { null }
        }

        /** The words after "vpn-home" that make home's keys; [network]: home's, which a router can't tell. null: not from here. */
        fun setUpWords(way: Way, network: String): List<String>? = when (way) {
            Way.linux -> listOf("setup", "linux")
            Way.router -> if (isNetwork(network)) listOf("setup", "router", "--lan", shellQuoted(network)) else null
            Way.mac -> null
        }

        /** Shares a thing or not, under [name] when given. null: an address or a name the server wouldn't take. */
        fun shareWords(address: String, on: Boolean, name: String? = null): List<String>? {
            if (!addressRule.matches(address) || (name != null && !nameRule.matches(name))) return null
            return listOfNotNull("share", shellQuoted(address), if (on) "on" else "off", name?.let { shellQuoted(it) })
        }

        /** Who can reach what's shared: devices, and "@person". Names the server wouldn't take are left out. */
        fun whoWords(who: List<String>): List<String> {
            val ok = who.filter { w -> if (w.startsWith("@")) w.length > 1 && w.none { it.isISOControl() } else isDevice(w) }
            return listOf("who") + if (ok.isEmpty()) listOf("none") else ok.map { shellQuoted(it) }
        }

        /** null: no HOME line. */
        fun parse(out: String): ServerHome? {
            fun field(s: String): String? = s.takeIf { it != "-" && it.isNotEmpty() }
            var h: ServerHome? = null
            val who = mutableListOf<String>()
            val things = mutableListOf<Thing>()
            for (line in out.split("\n")) {
                val f = line.split("\t")
                if (f[0] == "HOME" && f.size >= 7) {
                    val s = State.entries.firstOrNull { it.name == f[1] } ?: continue
                    h = ServerHome(s, Way.entries.firstOrNull { it.name == f[2] }, field(f[3]), field(f[4]), field(f[6]))
                    who.clear(); things.clear()
                } else if (f[0] == "HOMEWHO" && f.size >= 2) who += f[1]
                else if (f[0] == "HOMEDEV" && f.size >= 7) {
                    things += Thing(f[1], Kind.entries.firstOrNull { it.name == f[2] } ?: Kind.web, f[3], field(f[4]), f[5], f[6] == "on")
                }
            }
            return h?.copy(who = who, things = things)
        }

        /** The network this device is in, as a guess at home's: the private one on Wi-Fi or a cable. null: none. */
        fun ownNetwork(): String? = try {
            NetworkInterface.getNetworkInterfaces().asSequence()
                .filter { i -> i.isUp && !i.isLoopback && listOf("wlan", "eth", "en", "wl").any { i.name.startsWith(it) } }
                .flatMap { it.interfaceAddresses.asSequence() }
                .mapNotNull { a -> (a.address as? Inet4Address)?.let { networkOf(it.address, a.networkPrefixLength.toInt()) } }
                .firstOrNull()
        } catch (_: Exception) { null }

        /** "192.168.1.0/24" for an address and its prefix; null when that isn't a home network. */
        fun networkOf(address: ByteArray, prefix: Int): String? {
            if (address.size != 4 || prefix !in 1..32) return null
            val ip = address.fold(0L) { n, b -> (n shl 8) or (b.toLong() and 255) }
            val net = ip and (0xFFFFFFFFL shl (32 - prefix))
            val text = "${net shr 24}.${net shr 16 and 255}.${net shr 8 and 255}.${net and 255}/$prefix"
            return text.takeIf { isNetwork(it) }
        }
    }
}
