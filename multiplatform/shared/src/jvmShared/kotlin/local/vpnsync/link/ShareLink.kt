package local.vpnsync.link

import java.net.InetAddress
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.util.Base64

/**
 * A link of the three shapes VPN Sync's server writes, read: VLESS with Reality (server/bin/vpn-reality), Hysteria2
 * (server/addons/hysteria2.sh) and Shadowsocks 2022 (server/addons/shadowsocks.sh). A list of what is allowed, not a
 * reader of those formats in general: a link can come from someone else (a TV takes them), and it decides what the
 * core is told to do, so a parameter the server doesn't write, one written twice or one missing refuses the whole link.
 * The same link then means the same to us and to the core.
 *
 * None of these prints anything but its kind: they hold keys, and what is printed ends up in logs and test output.
 */
sealed class ShareLink {
    abstract val type: LinkType
    /** A name, or an address (IPv6 without its brackets). */
    abstract val host: String
    abstract val port: Int

    /** "203.0.113.7:443", for the screen and the name's lookup. */
    val endpoint: String get() = if (':' in host) "[$host]:$port" else "$host:$port"

    data class Reality(
        override val host: String, override val port: Int, val id: String, val serverName: String,
        val fingerprint: String, val publicKey: String, val shortId: String,
    ) : ShareLink() {
        override val type get() = LinkType.Reality
        override fun toString(): String = "ShareLink(${type.id})"
    }

    data class Hysteria2(
        override val host: String, override val port: Int, val password: String, val serverName: String,
        /** The server certificate's SHA-256 in hex; null: the link names none, and it is then not connected with. */
        val pin: String?,
        /** Salamander's password, when the packets are disguised with it. */
        val obfsPassword: String?,
        /** "FROM-TO" for port hopping. */
        val hop: String?,
    ) : ShareLink() {
        override val type get() = LinkType.Hysteria2
        override fun toString(): String = "ShareLink(${type.id})"
    }

    data class Shadowsocks(
        override val host: String, override val port: Int, val method: String,
        /** "SERVERKEY:USERKEY". */
        val password: String,
    ) : ShareLink() {
        override val type get() = LinkType.Shadowsocks
        override fun toString(): String = "ShareLink(${type.id})"
    }

    companion object {
        /** The server's longest is some 500; this is room for a long name, and a bound on what is looked at. */
        private const val MAX = 2048

        /** The type a link of this scheme is, told from how [text] starts alone. */
        fun schemeOf(text: String): LinkType? = SCHEMES.entries.firstOrNull { text.startsWith(it.key) }?.value

        /**
         * Whether [text] has a user and a server after its scheme, readable or not: what a device's link file holds
         * before anything is said about whether this app can use it.
         */
        fun holdsLink(text: String, type: LinkType): Boolean =
            schemeOf(text) == type && text.substringAfter("://").substringBefore('#').indexOf('@') > 0

        /** [text] read, or null when it isn't one of the server's links, whole. One line, as the server's file holds it. */
        fun parse(text: String): ShareLink? {
            val line = text.removeSuffix("\n").removeSuffix("\r")
            if (line.length > MAX) return null
            val type = schemeOf(line) ?: return null
            val rest = line.substringAfter("://")
            val main = rest.substringBefore('#')
            if (main.any { it !in '!'..'~' }) return null
            // the name after "#": read and dropped, but it must be one
            if ('#' in rest) {
                val name = rest.substringAfter('#')
                if (name.any { it == '#' || it.isWhitespace() || it.isISOControl() } || decoded(name) == null) return null
            }
            val before = main.substringBefore('?')
            val query = if ('?' in main) parameters(main.substringAfter('?')) ?: return null else emptyMap()
            val authority = before.substringBefore('/')
            val path = before.substring(authority.length)
            // Hysteria2's links have the "/" in front of the "?", the others nothing
            if (path != if (type == LinkType.Hysteria2) "/" else "") return null
            if (authority.count { it == '@' } != 1) return null
            val user = authority.substringBefore('@')
            val server = authority.substringAfter('@')
            val bracketed = server.startsWith("[")
            val host = if (bracketed) server.drop(1).substringBefore(']') else server.substringBeforeLast(':', "")
            val after = if (bracketed) server.substringAfter(']', "") else server.substring(host.length)
            if (if (bracketed) !isIpv6(host) else !(isIpv4(host) || NAME.matches(host))) return null
            if (!after.startsWith(":")) return null
            val port = port(after.drop(1)) ?: return null
            return when (type) {
                LinkType.Reality -> reality(host, port, user, query)
                LinkType.Hysteria2 -> hysteria2(host, port, user, query)
                LinkType.Shadowsocks -> shadowsocks(host, port, user, query)
                else -> null
            }
        }

        private fun reality(host: String, port: Int, id: String, q: Map<String, String>): ShareLink? {
            if (!UUID.matches(id) || !REALITY.containsAll(q.keys)) return null
            // (what has one value the server writes: XHTTP, "type=xhttp", is refused here with its path and mode)
            if (q["encryption"] != "none" || q["flow"] != "xtls-rprx-vision" || q["security"] != "reality" || q["type"] != "tcp") return null
            if (q["headerType"].let { it != null && it != "none" } || q["fp"] != "chrome") return null
            val sni = q["sni"]?.takeIf { it.length <= 253 && SNI.matches(it) } ?: return null
            val pbk = q["pbk"]?.takeIf { X25519.matches(it) } ?: return null
            val sid = q["sid"]?.takeIf { SHORT_ID.matches(it) } ?: return null
            return Reality(host, port, id, sni, "chrome", pbk, sid)
        }

        private fun hysteria2(host: String, port: Int, user: String, q: Map<String, String>): ShareLink? {
            if (!HYSTERIA2.containsAll(q.keys) || ':' in user) return null
            val password = decoded(user)?.takeIf { it.length in 1..256 } ?: return null
            val sni = q["sni"]?.takeIf { it.length <= 253 && SNI.matches(it) } ?: return null
            // "don't check the certificate" is what other apps are told; the pin is what is held to
            if (q["insecure"].let { it != null && it != "1" }) return null
            val pin = q["pinSHA256"]?.also { if (!PIN.matches(it)) return null }
            if (q["obfs"].let { it != null && it != "salamander" }) return null
            val obfsPassword = q["obfs-password"]?.also { if (it.length !in 4..256) return null }
            if ((q["obfs"] == null) != (obfsPassword == null)) return null
            val hop = q["mport"]?.also { if (!isRange(it)) return null }
            return Hysteria2(host, port, password, sni, pin, obfsPassword, hop)
        }

        /** SIP002: "method:serverkey:userkey" in base 64 for URLs, without its padding, as the user. */
        private fun shadowsocks(host: String, port: Int, user: String, q: Map<String, String>): ShareLink? {
            if (q.isNotEmpty() || !BASE64URL.matches(user)) return null
            val plain = try { utf8(Base64.getUrlDecoder().decode(user)) } catch (_: IllegalArgumentException) { null } ?: return null
            val parts = plain.split(':')
            if (parts.size != 3 || parts[0] != METHOD || !KEY16.matches(parts[1]) || !KEY16.matches(parts[2])) return null
            return Shadowsocks(host, port, METHOD, "${parts[1]}:${parts[2]}")
        }

        /** "a=b&c=d" with every name once; values are percent-decoded ("+" is itself: the server writes no spaces). */
        private fun parameters(query: String): Map<String, String>? {
            val out = mutableMapOf<String, String>()
            for (p in query.split('&')) {
                val name = p.substringBefore('=', "")
                if (name.isEmpty() || name in out) return null
                out[name] = decoded(p.substringAfter('=')) ?: return null
            }
            return out
        }

        /** [s] without its percent escapes; null when one is broken, or what comes out isn't text or holds control characters. */
        private fun decoded(s: String): String? {
            val bytes = java.io.ByteArrayOutputStream()
            var i = 0
            while (i < s.length) {
                if (s[i] == '%') {
                    val hex = s.substring(i + 1, minOf(i + 3, s.length))
                    if (!HEX_BYTE.matches(hex)) return null
                    bytes.write(hex.toInt(16))
                    i += 3
                } else {
                    val end = s.indexOf('%', i).let { if (it < 0) s.length else it }
                    bytes.write(s.substring(i, end).toByteArray(Charsets.UTF_8))
                    i = end
                }
            }
            return utf8(bytes.toByteArray())?.takeIf { d -> d.none { it.isISOControl() } }
        }

        private fun utf8(b: ByteArray): String? = try {
            Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT).onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(b)).toString()
        } catch (_: java.nio.charset.CharacterCodingException) { null }

        private fun port(s: String): Int? = if (PORT.matches(s)) s.toInt().takeIf { it <= 65535 } else null

        /** The server's range for port hopping: 10 to 1000 ports from 1024 up. */
        private fun isRange(s: String): Boolean {
            val m = RANGE.matchEntire(s) ?: return false
            val (from, to) = m.destructured
            return from.toInt() >= 1024 && to.toInt() <= 65535 && to.toInt() - from.toInt() in 9..999
        }

        /** Four numbers and nothing else: "127.1" or "0x7f.0.0.1" are not addresses here (nor names, see [NAME]). */
        private fun isIpv4(s: String): Boolean = IPV4.matches(s)

        /** (Only what has a colon and these characters is given to the system's reader, which then looks nothing up.) */
        private fun isIpv6(s: String): Boolean =
            ':' in s && IPV6_CHARACTERS.matches(s) && try { InetAddress.getByName(s); true } catch (_: java.net.UnknownHostException) { false }

        /** An address as it is written, so that a core given it looks nothing up. */
        fun isAddress(s: String): Boolean = isIpv4(s) || isIpv6(s)

        /**
         * Whether [host] can be a server out on the internet: not this device, its own network or no address at all. A name
         * is taken as one, except the ones that always mean this device; where it leads isn't known before it's looked up.
         */
        fun isPublic(host: String): Boolean {
            if (isIpv4(host)) return isPublic(InetAddress.getByName(host).address)
            if (isIpv6(host)) return isPublic(InetAddress.getByName(host).address)
            val name = host.lowercase()
            return NAME.matches(name) && !name.endsWith(".localhost") && !name.endsWith(".localdomain")
        }

        private fun isPublic(b: ByteArray): Boolean {
            val first = b[0].toInt() and 0xff
            val second = b[1].toInt() and 0xff
            if (b.size == 4) {
                // this network and this device, private, link-local, multicast and above; a provider's shared addresses,
                // the ones for protocol work and for tests between networks
                return !(first == 0 || first == 10 || first == 127 || first >= 224 || first == 169 && second == 254 ||
                    first == 172 && second in 16..31 || first == 192 && second == 168 || first == 100 && second in 64..127 ||
                    first == 192 && second == 0 && b[2].toInt() == 0 || first == 198 && second in 18..19)
            }
            // an IPv4 address carried inside an IPv6 one (64:ff9b::/96, 2002::/16) is as public as that one is
            if (first == 0 && second == 0x64 && b[2] == 0xff.toByte() && b[3] == 0x9b.toByte() && b.slice(4..11).all { it == 0.toByte() }) return isPublic(b.copyOfRange(12, 16))
            if (first == 0x20 && second == 0x02) return isPublic(b.copyOfRange(2, 6))
            // unspecified, loopback and IPv4 written as IPv6; unique local, link- and site-local, multicast
            return !(b.take(12).all { it == 0.toByte() } || first and 0xfe == 0xfc || first == 0xfe && second and 0x80 != 0 || first == 0xff)
        }

        private const val METHOD = "2022-blake3-aes-128-gcm"
        private val SCHEMES = mapOf("vless://" to LinkType.Reality, "hysteria2://" to LinkType.Hysteria2, "ss://" to LinkType.Shadowsocks)
        private val REALITY = setOf("encryption", "flow", "security", "sni", "fp", "pbk", "sid", "type", "headerType")
        private val HYSTERIA2 = setOf("obfs", "obfs-password", "sni", "mport", "insecure", "pinSHA256")
        private val IPV4 = Regex("""((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])""")
        private val IPV6_CHARACTERS = Regex("[0-9A-Fa-f:.]{2,45}")
        /** The server's HOST_RE (lib/common.sh): a dot, and a last part that starts with a letter. */
        internal val NAME = Regex("""(?=.{1,253}$)([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]([A-Za-z0-9-]{0,61}[A-Za-z0-9])""")
        /** What vpn-reality takes for the site it looks like, except one that begins with "." or "-": the core refuses that. */
        private val SNI = Regex("""[A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z]{2,}""")
        private val PORT = Regex("[1-9][0-9]{0,4}")
        private val RANGE = Regex("([1-9][0-9]{3,4})-([1-9][0-9]{3,4})")
        private val HEX_BYTE = Regex("[0-9A-Fa-f]{2}")
        private val UUID = Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
        /** 32 bytes in base 64 for URLs, without padding. */
        private val X25519 = Regex("[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]")
        private val SHORT_ID = Regex("[0-9a-f]{16}")
        private val PIN = Regex("[0-9a-f]{64}")
        private val BASE64URL = Regex("[A-Za-z0-9_-]+")
        /** 16 bytes in base 64. */
        private val KEY16 = Regex("""[A-Za-z0-9+/]{21}[AQgw]==""")
    }
}
