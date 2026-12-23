package local.vpnsync.model

import java.net.InetAddress
import local.vpnsync.tr

// Am I protected? (shared/Protection.swift): one answer from what the internet and this device say. Which address do
// public services see, over IPv4 and IPv6; does each DNS server lie on the VPN's side; is the VPN a tunnel, or a proxy
// that some programs use and others don't. The asking is in probe/ProtectionCheck.kt; here is what it means.

/** servers: each one's addresses. [android]: a phone, else a computer (the words, and what to do about IPv6). */
data class Protection(val seen: Seen, private val servers: Map<String, Set<String>>, val android: Boolean = false) {
    /** How traffic leaves: through a VPN's interface, a proxy set in the system, or neither. */
    enum class Way { tunnel, proxy, open }

    data class Resolver(val address: String, val side: Side) {
        /** Through the tunnel; around it; a program on this device. */
        enum class Side { inside, outside, own }
    }

    /** What was found. (null: nobody answered) */
    data class Seen(
        val v4: String? = null,
        val v6: String? = null,
        val way: Way,
        /** IPv6 leaves around the tunnel. */
        val v6Outside: Boolean = false,
        val resolvers: List<Resolver> = emptyList(),
        /** Some addresses leave around the tunnel, as a China Direct profile has it. */
        val split: Boolean = false,
    )

    enum class Key { address, names, around }
    enum class Level { good, bad, unknown }
    data class Row(val key: Key, val level: Level, val title: String, val text: String)

    /** "this computer", in the middle of a sentence. */
    val here: String get() = if (android) tr("this phone") else tr("this computer")
    val deviceTitle: String get() = deviceTitle(android)

    /** The server the internet sees in this device's place. (IPv4 counts when there is some: ours over IPv6 alone hides only half.) */
    val server: String? = (seen.v4 ?: seen.v6)?.let { plain(it) }.let { a ->
        servers.filter { (_, all) -> a != null && all.any { plain(it) == a } }.keys.sorted().firstOrNull()
    }

    /** No VPN on this device, and still a server's address: it's on the server's own network, or behind a router that uses the VPN. */
    val bare: Boolean get() = server != null && seen.way == Way.open
    /** This device's own VPN leads to the server. */
    val through: Boolean get() = server != null && !bare

    // MARK: the answer

    enum class Answer { yes, almost, no, offline }

    val answer: Answer
        get() = when {
            seen.v4 == null && seen.v6 == null -> Answer.offline
            server == null -> Answer.no
            bare || rows.any { it.level == Level.bad } -> Answer.almost
            else -> Answer.yes
        }

    val headline: String
        get() = when (answer) {
            Answer.yes -> tr("You're protected")
            Answer.no -> tr("You're not protected")
            Answer.offline -> tr("Nobody answered")
            Answer.almost -> when {
                bare -> tr("No VPN on %@", here)
                row(Key.names).level == Level.bad -> tr("Almost: site names are leaking")
                seen.way == Way.proxy -> tr("Almost: some programs go around the VPN")
                else -> tr("Almost: IPv6 goes around the VPN")
            }
        }

    val summary: String
        get() {
            val s = server ?: ""
            return when (answer) {
                Answer.yes -> if (seen.split) tr("Your traffic goes through %@, except to sites the VPN's profile sends directly.", s) else if (row(Key.names).level == Level.unknown) tr("Your traffic goes through %@.", s) else tr("Everything from %@ goes through %@.", here, s)
                Answer.almost -> when {
                    bare -> tr("Websites see %@'s address all the same: the network you're on is %@'s own, or goes through it.", s, s)
                    row(Key.names).level == Level.bad -> tr("Your traffic goes through %@, but your local network can see which sites you open.", s)
                    seen.way == Way.proxy -> tr("%@ carries the programs that use the proxy set on %@, and no others.", s, here)
                    else -> tr("Your traffic goes through %@, except to sites that are reached over IPv6.", s)
                }
                Answer.no ->
                    if (seen.way == Way.open) tr("The internet sees %@ as it is. Connect the VPN, then check again.", here)
                    else if (seen.way == Way.proxy) tr("A proxy is on, but the internet doesn't see one of your servers.")
                    else tr("A VPN is on, but the internet doesn't see one of your servers.")
                Answer.offline -> tr("Is %@ online? Check again in a moment.", here)
            }
        }

    val rows: List<Row> get() = Key.entries.map { row(it) }

    fun row(k: Key): Row {
        val s = server ?: ""
        fun r(l: Level, t: String, x: String) = Row(k, l, t, x)
        val unknown = tr("Not known: nobody answered.")
        when (k) {
            Key.address -> {
                val a = seen.v4 ?: seen.v6 ?: return r(Level.unknown, tr("Your address"), unknown)
                if (bare) return r(Level.unknown, tr("Websites see %@'s address", s), tr("It's this network's, not hidden by a VPN on %@.", here))
                // (what is seen over IPv4 counts; IPv6 has its own row)
                if (server != null) return r(Level.good, tr("Your address is hidden"), tr("Websites see %@'s address, not yours.", s))
                return r(Level.bad, if (seen.way == Way.open) tr("Your address is visible") else tr("Another address than your servers'"), tr("Websites see %@.", a))
            }
            Key.names -> {
                val good = tr("Site names stay private")
                val bad = tr("Site names are visible")
                if (seen.way == Way.proxy && server != null) return r(Level.good, good, tr("%@ looks them up for the programs that use the proxy.", s))
                seen.resolvers.firstOrNull { it.side == Resolver.Side.outside }?.let { x ->
                    if (bare) return r(Level.unknown, tr("Site names"), tr("%@ asks %@ for them.", here.replaceFirstChar { it.uppercase() }, x.address))
                    return r(Level.bad, bad, tr("%@ asks %@ for them, outside the VPN.", here.replaceFirstChar { it.uppercase() }, x.address))
                }
                if (seen.resolvers.isEmpty() || seen.resolvers.any { it.side == Resolver.Side.own }) {
                    return r(Level.unknown, tr("Site names"), if (seen.resolvers.isEmpty()) tr("It isn't known who looks them up.")
                        else tr("A program on %@ looks them up; where it asks can't be seen from here.", here))
                }
                return r(Level.good, good, if (server == null) tr("They are looked up through the VPN.") else tr("They are looked up through %@.", s))
            }
            Key.around -> {
                val good = tr("Nothing slips around the VPN")
                if (seen.v4 == null && seen.v6 == null) return r(Level.unknown, tr("Around the VPN"), unknown)
                if (bare) return r(Level.unknown, tr("Around the VPN"), tr("No VPN is on."))
                if (seen.way == Way.open) return r(Level.bad, tr("Everything goes around it"), tr("No VPN is on."))
                if (seen.way == Way.proxy) return r(Level.bad, tr("Some programs go around the VPN"), tr("Those that don't use the proxy connect directly."))
                if (seen.v6 != null && seen.v6Outside) return r(Level.bad, tr("IPv6 goes around the VPN"), tr("Websites can also see %@, which is yours.", seen.v6))
                if (seen.split) return r(Level.unknown, tr("Some sites go directly"), tr("The VPN's profile leaves them out, as China Direct does for Chinese sites."))
                if (seen.v6 == null) return r(Level.good, good, tr("There is no IPv6 here that could."))
                return r(Level.good, good, if (server == null) tr("IPv6 goes through the VPN too.") else tr("IPv6 goes through %@ too.", s))
            }
        }
    }

    // MARK: what helps

    /** What to do about a row that isn't good, in steps. */
    fun fix(k: Key): List<String> {
        if (row(k).level != Level.bad || answer != Answer.almost) return emptyList()
        val settings = if (android) tr("Still so? In Settings, open your Wi-Fi network, then its IP settings.")
        else tr("Still so? In your computer's network settings, open the connection you use.")
        return when {
            k == Key.address -> emptyList()
            k == Key.names -> listOf(
                tr("Turn the VPN off and on again, then check again. Most times that does it."), settings,
                tr("Under DNS, remove what is there and add %@. It is then asked through the VPN.", resolver),
            )
            seen.way == Way.proxy -> listOf(tr("In your VPN app, turn on TUN or VPN mode in place of the system proxy. Then every program goes through it."))
            android -> listOf(
                tr("Connect with WireGuard in place of OpenVPN: it takes IPv6 along."),
                tr("Or use mobile data or another Wi-Fi: this one gives IPv6 addresses."),
            )
            else -> listOf(
                tr("Connect with WireGuard in place of OpenVPN: it takes IPv6 along."), settings,
                tr("There, turn IPv6 off for this connection."),
            )
        }
    }

    /** Under the picture of the route: what goes past the server. */
    val past: String?
        get() {
            if (answer != Answer.almost || bare) return null
            val x = seen.resolvers.firstOrNull { it.side == Resolver.Side.outside }
            if (row(Key.names).level == Level.bad && x != null) return tr("Site names go straight from %@ to %@", here, x.address)
            return if (seen.way == Way.proxy) tr("Programs without the proxy go straight to the internet")
            else tr("IPv6 goes straight from %@ to the internet", here)
        }

    companion object {
        /** The DNS server to copy, when one is set by hand. */
        const val resolver = "9.9.9.9"
        val note: String get() = tr("Asks public services which address they see. Nothing about you or your servers is sent.")
        fun deviceTitle(android: Boolean): String = if (android) tr("This phone") else tr("This computer")

        /** An IPv4 address written out (no name is ever looked up). */
        fun isV4(a: String): Boolean = v4.matches(a)
        /** An IPv6 address (an IPv4 one written as IPv6 isn't one). */
        fun isV6(a: String): Boolean = v6(a) != null

        private val v4 = Regex("""((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)""")
        private val v6Chars = Regex("[0-9a-fA-F:.]+")

        // (only hex digits, colons and dots, with a colon: getByName reads it as an address and asks no one)
        private fun v6(a: String): java.net.Inet6Address? =
            if (':' !in a || !v6Chars.matches(a)) null
            else try { InetAddress.getByName(a) as? java.net.Inet6Address } catch (_: Exception) { null }

        /** An address as one spelling, so that two can be compared. */
        fun plain(a: String): String {
            val t = a.trim('[', ']', ' ', '\n')
            return v6(t)?.hostAddress ?: t
        }
    }
}
