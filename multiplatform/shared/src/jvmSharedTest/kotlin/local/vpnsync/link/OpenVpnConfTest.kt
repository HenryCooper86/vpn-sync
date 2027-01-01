package local.vpnsync.link

import local.vpnsync.tv.WireGuardConf.Problem
import java.io.File
import java.util.Base64
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** A PEM block of made-up bytes: the shape of one, and nothing more. */
private fun pem(label: String, size: Int, seed: Int): String =
    "-----BEGIN $label-----\n" + Base64.getEncoder().encodeToString(Random(seed).nextBytes(size)).chunked(64).joinToString("\n") +
        "\n-----END $label-----\n"

private val CA = "<ca>\n${pem("CERTIFICATE", 800, 1)}</ca>\n"
/** Easy-RSA puts the certificate in words in front of it. */
private val CERT = "<cert>\nCertificate:\n    Data:\n        Version: 3 (0x2)\n        Subject: CN=phone\n" +
    "    Signature Value:\n        0a:1b:2c\n${pem("CERTIFICATE", 820, 2)}</cert>\n"
private val KEY = "<key>\n${pem("PRIVATE KEY", 1200, 3)}</key>\n"
private val STATIC = "-----BEGIN OpenVPN Static key V1-----\n" +
    Random(4).nextBytes(256).joinToString("") { "%02x".format(it.toInt() and 0xff) }.chunked(32).joinToString("\n") +
    "\n-----END OpenVPN Static key V1-----\n"
private val TLS = "<tls-crypt>\n$STATIC</tls-crypt>\n"

/** A device's profile as the server writes it, with [remotes] for its "remote" lines. */
internal fun ovpnProfile(remotes: String = "remote 203.0.113.9 1194\n", proto: String = "udp"): String =
    "client\ndev tun\nproto $proto\n${remotes}resolv-retry infinite\nnobind\npersist-key\npersist-tun\nremote-cert-tls server\n" +
        "auth SHA512\nignore-unknown-option block-outside-dns\nverb 3\n\n$CERT\n$KEY\n$CA\n$TLS\n"

private const val SECOND = "remote 203.0.113.9 1194\n# vpn-sync: second port\nremote 203.0.113.9 443 tcp\nserver-poll-timeout 10\n"
private const val SIX = "# vpn-sync: IPv6\nremote 2600:1f18::5 1194\nserver-poll-timeout 10\n"

class OpenVpnConfTest {
    private val good = ovpnProfile()

    private fun remotes(text: String): List<OpenVpnConf.Remote> {
        assertNull(OpenVpnConf.problem(text))
        return OpenVpnConf.parse(text)!!.remotes
    }

    @Test fun whatTheServerWritesIsTaken() {
        assertEquals(listOf(OpenVpnConf.Remote("203.0.113.9", 1194, "udp")), remotes(good))
        assertEquals("tcp", remotes(ovpnProfile("remote 203.0.113.9 443\n", "tcp")).single().proto)
        assertEquals("tcp", remotes(ovpnProfile(proto = "tcp-client")).single().proto)
        // a name: dynamic DNS
        assertEquals("vpn.example.org:1194", remotes(ovpnProfile("remote vpn.example.org 1194\n")).single().endpoint)
        // vpn-openvpn-fallback, vpn-ipv6 and both at once
        assertEquals(listOf("udp", "tcp"), remotes(ovpnProfile(SECOND)).map { it.proto })
        assertEquals(listOf("203.0.113.9:1194", "[2600:1f18::5]:1194"), remotes(ovpnProfile("remote 203.0.113.9 1194\n$SIX")).map { it.endpoint })
        assertEquals(listOf("203.0.113.9:1194", "203.0.113.9:443", "[2600:1f18::5]:1194"), remotes(ovpnProfile(SECOND + SIX)).map { it.endpoint })
        // a certificate with no words in front, and lines the profile can do without
        assertNull(OpenVpnConf.problem(good.replace(CERT, "<cert>\n${pem("CERTIFICATE", 820, 2)}</cert>\n")))
        for (l in listOf("resolv-retry infinite\n", "nobind\n", "persist-key\n", "persist-tun\n", "verb 3\n",
            "ignore-unknown-option block-outside-dns\n")) assertNull(OpenVpnConf.problem(good.replace(l, "")), l)
    }

    @Test fun howLongItMayTakeComesFromTheProfile() {
        fun patience(text: String) = ProfileCheck.patience(TypedProfile(LinkType.OpenVPN, text))
        assertEquals(LinkModel.PATIENCE_MS, patience(good))
        // more than twice what the library waits before it goes on to the second server, and as much for a third
        assertEquals(27_000L, patience(ovpnProfile(SECOND)))
        assertEquals(39_000L, patience(ovpnProfile(SECOND + SIX)))
        assertEquals(47_000L, patience(ovpnProfile(SECOND.replace("timeout 10", "timeout 20"))))
        assertEquals(LinkModel.PATIENCE_MS, patience(ovpnProfile(SECOND.replace("timeout 10", "timeout 1"))))
        // the later of two counts, as it does for the library
        assertEquals(24_000L, patience(ovpnProfile(SECOND + SIX.replace("timeout 10", "timeout 5"))))
        for (p in listOf(TypedProfile(LinkType.WireGuard, profile("203.0.113.7")), TypedProfile(LinkType.Reality, realityLink()), TypedProfile(LinkType.OpenVPN, "client")))
            assertEquals(LinkModel.PATIENCE_MS, ProfileCheck.patience(p))
    }

    @Test fun theLibraryIsGivenAddressesAndNoComments() {
        val text = ovpnProfile("remote vpn.example.org 1194\n# vpn-sync: second port\nremote vpn.example.org 443 tcp\nserver-poll-timeout 10\n# vpn-sync: IPv6\nremote 2600:1f18::5 1194\nserver-poll-timeout 10\n")
        val asked = mutableListOf<String>()
        val given = OpenVpnConf.forLibrary(text) { asked += it; if (':' in it) it else "203.0.113.9" }!!
        assertEquals(listOf("vpn.example.org", "2600:1f18::5"), asked)          // (once each: both lines go to the same place)
        assertEquals(text.lines().filter { !it.startsWith("#") }.joinToString("\n").replace("vpn.example.org", "203.0.113.9"), given)
        assertEquals(listOf("203.0.113.9:1194", "203.0.113.9:443", "[2600:1f18::5]:1194"), remotes(given).map { it.endpoint })
        // nothing to look up and nothing to leave out: it's the same, byte for byte
        assertEquals(good, OpenVpnConf.forLibrary(good) { it })
        assertNull(OpenVpnConf.forLibrary(text) { null })
    }

    private fun refused(problem: Problem, text: String, what: String) {
        assertEquals(problem, OpenVpnConf.problem(text), what)
        assertNull(OpenVpnConf.parse(text), what)
    }

    /** [good] with [line] added before its blocks. */
    private fun with(line: String) = good.replace("verb 3\n", "verb 3\n$line\n")

    @Test fun whatTheServerDoesNotWriteIsRefused() {
        for (l in listOf("script-security 2", "up /bin/sh", "down /tmp/x", "route-up x", "route-pre-down x", "ipchange x",
            "plugin evil.so", "tls-verify x")) refused(Problem.Programs, with(l), l)
        val lines = listOf("management 127.0.0.1 7505", "management-client", "management-hold", "log /sdcard/x", "log-append x",
            "status /tmp/s", "writepid /tmp/p", "cd /", "chroot /tmp", "user nobody", "group nogroup", "config other.ovpn",
            "setenv CLIENT_CERT 0", "setenv opt block-outside-dns", "auth-user-pass", "auth-user-pass pass.txt", "askpass k.txt",
            "pkcs12 a.p12", "http-proxy 10.0.0.1 8080", "socks-proxy 10.0.0.1", "dev-node x", "iproute /bin/sh", "tls-engine x",
            "engine x", "<connection>", "compress", "compress lz4", "comp-lzo", "allow-compression yes", "route-nopull",
            "pull-filter ignore redirect-gateway", "redirect-gateway def1", "dhcp-option DNS 10.0.0.1", "block-outside-dns",
            "route 10.0.0.0 255.0.0.0", "cipher none", "data-ciphers none", "key-direction 1", "verify-x509-name x name",
            "ca ca.crt", "cert phone.crt", "key phone.key", "tls-crypt tc.key", "tls-auth ta.key 1", "secret static.key",
            "--up /bin/sh", "UP /bin/sh", "Client", "\"up\" /bin/sh", "'up' /bin/sh", "u\\p /bin/sh", "; comment", "# comment",
            "# OVPN_ACCESS_SERVER_PROFILE=x", "  ", " up /bin/sh", "[Interface]", "</ca>")
        for (l in lines) refused(Problem.NotAProfile, with(l), l)
        for (tag in listOf("connection", "extra-certs", "pkcs12", "secret", "tls-auth", "dh", "auth-user-pass", "CA")) {
            refused(Problem.NotAProfile, good + "<$tag>\nx\n</$tag>\n", tag)
        }
    }

    @Test fun aLineSpeltAnotherWayIsRefused() {
        val changes = listOf(
            "client" to "CLIENT", "client" to "client x", "client" to "client ", "dev tun" to "dev tap", "dev tun" to "dev  tun",
            "dev tun" to "dev\ttun", "dev tun" to "dev tun0", "dev tun" to "Dev tun", "dev tun" to "dev \"tun\"", "dev tun" to "dev tun # x",
            "dev tun" to "dev tun;x", "dev tun" to "dev \\\ntun", "proto udp" to "proto udp4", "proto udp" to "proto tcp-server",
            "resolv-retry infinite" to "resolv-retry 5", "remote-cert-tls server" to "remote-cert-tls client",
            "auth SHA512" to "auth none", "auth SHA512" to "auth SHA1", "verb 3" to "verb 11", "verb 3" to "verb 03",
            "ignore-unknown-option block-outside-dns" to "ignore-unknown-option up",
            "ignore-unknown-option block-outside-dns" to "ignore-unknown-option block-outside-dns up",
        )
        for ((from, to) in changes) refused(Problem.NotAProfile, good.replaceFirst("$from\n", "$to\n"), to)
        for (r in listOf("remote 203.0.113.9", "remote 203.0.113.9 0", "remote 203.0.113.9 65536", "remote 203.0.113.9 -1",
            "remote 203.0.113.9 01194", "remote 203.0.113.9 1194 sctp", "remote 203.0.113.9 1194 udp x", "remote 127.1 1194",
            "remote 0x7f.0.0.1 1194", "remote localhost 1194", "remote [2001:db8::1] 1194", "remote fe80::1%wlan0 1194",
            "remote a_b.example.org 1194", "remote example.org. 1194", "remote \"vpn.example.org\" 1194", "remote /tmp/s unix")) {
            refused(Problem.NotAProfile, ovpnProfile("$r\n"), r)
        }
    }

    @Test fun theWholeTextIsLookedAt() {
        refused(Problem.NotAProfile, good.replace("\n", "\r\n"), "CRLF")
        refused(Problem.NotAProfile, good.replace("dev tun\n", "dev tun\rup x\n"), "CR")
        refused(Problem.NotAProfile, "\uFEFF$good", "BOM")
        refused(Problem.NotAProfile, good + "\u0000", "NUL")
        refused(Problem.NotAProfile, with("remote é.example.org 1"), "not ASCII")
        refused(Problem.NotAProfile, good + "\u2028up x\n", "line separator")
        refused(Problem.NotAProfile, good + "\n".repeat(64 * 1024), "too large")
        refused(Problem.NotAProfile, good.replace("Subject: CN=phone", "Subject: CN=" + "a".repeat(500)), "long line")
    }

    @Test fun eachLineOnceAndNoMoreServersThanTheServerNames() {
        for (l in listOf("client", "dev tun", "proto udp", "proto tcp", "nobind", "persist-key", "persist-tun", "auth SHA512",
            "remote-cert-tls server", "resolv-retry infinite", "verb 3", "ignore-unknown-option block-outside-dns")) {
            refused(Problem.NotAProfile, with(l), l)
        }
        refused(Problem.NotAProfile, ovpnProfile("remote 203.0.113.9 1\n".repeat(4)), "four servers")
        refused(Problem.NotAProfile, ovpnProfile(SECOND + SECOND.substringAfter('\n')), "a mark twice")
        refused(Problem.NotAProfile, with("server-poll-timeout 10"), "a wait with one server")
        refused(Problem.NotAProfile, ovpnProfile(SECOND + "server-poll-timeout 10\n"), "two waits with two servers")
        refused(Problem.NotAProfile, ovpnProfile(SECOND.replace("timeout 10", "timeout 0")), "no wait")
        refused(Problem.NotAProfile, ovpnProfile(SECOND.replace("timeout 10", "timeout 121")), "a long wait")
    }

    @Test fun blocksAreWhole() {
        for ((name, block) in listOf("ca" to CA, "cert" to CERT, "key" to KEY, "tls-crypt" to TLS)) {
            refused(Problem.NotWhole, good.replace(block, ""), "no $name")
            refused(Problem.NotAProfile, good + block, "$name twice")
            refused(Problem.NotWhole, good.substringBefore("</$name>"), "$name cut off")
            refused(Problem.NotAProfile, good.replace(block, "<$name>\n</$name>\n"), "$name empty")
            refused(Problem.NotAProfile, good.replace(block, block.replace("</$name>", "</$name> ")), "$name's end with a space")
            refused(Problem.NotAProfile, good.replace(block, block.replace("-----END", "up /bin/sh\n-----END")), "a directive in $name")
            refused(Problem.NotAProfile, good.replace(block, block.replace("</$name>", "up /bin/sh\n</$name>")), "after $name's end line")
            refused(Problem.NotAProfile, good.replace(block, block.replace("-----BEGIN", "up /bin/sh\n-----BEGIN")), "before $name's start")
            refused(Problem.NotAProfile, good.replace(block, block.replace("-----END", "\n-----END")), "a blank line in $name")
            refused(Problem.NotAProfile, good.replace(block, block.replace("-----END", "# x\n-----END")), "a comment in $name")
            refused(Problem.NotAProfile, good.replace(block, block.replace("<$name>", "<$name> # x")), "$name's tag with more")
        }
        refused(Problem.NotAProfile, good.replace("</ca>", "</cert>"), "mismatched")
        refused(Problem.NotAProfile, good.replace(CA, CA.replace("-----END", "<key>\n-----END")), "nested")
        refused(Problem.NotAProfile, good.replace("Subject: CN=phone", "</cert>"), "an end in the words")
        refused(Problem.NotAProfile, good.replace("        Subject:", "<up>"), "a tag in the words")
        refused(Problem.NotAProfile, good.replace(CA, "<ca>\n${pem("CERTIFICATE", 30, 5).repeat(2)}</ca>\n"), "two certificates")
        refused(Problem.NotAProfile, good.replace(KEY, "<key>\n${pem("ENCRYPTED PRIVATE KEY", 30, 5)}</key>\n"), "a locked key")
        refused(Problem.NotAProfile, good.replace(CA, "<ca>\n-----BEGIN CERTIFICATE-----\nab=c\n-----END CERTIFICATE-----\n</ca>\n"), "not base 64")
        refused(Problem.NotAProfile, good.replace(TLS, "<tls-crypt>\n${pem("OpenVPN Static key V1", 256, 6)}</tls-crypt>\n"), "not hex")
        for (l in listOf("client", "dev tun", "proto udp", "remote 203.0.113.9 1194", "remote-cert-tls server", "auth SHA512")) {
            refused(Problem.NotWhole, good.replace("$l\n", ""), "no $l")
        }
    }

    @Test fun nothingPrintsTheKeys() {
        val printed = OpenVpnConf.parse(good).toString() + TypedProfile(LinkType.OpenVPN, good)
        assertTrue("BEGIN" !in printed && KEY.lines()[2] !in printed)
    }

    /**
     * Profiles a real server wrote, when VPNSYNC_OVPN_TRIAL names a folder of them (they hold keys, so none is kept
     * here, and only a file's name is said).
     */
    @Test fun aRealServersProfilesPass() {
        val folder = System.getenv("VPNSYNC_OVPN_TRIAL") ?: return
        val files = File(folder).listFiles { f -> f.extension == "ovpn" }.orEmpty().sorted()
        assertTrue(files.isNotEmpty(), "no .ovpn files")
        for (f in files) {
            val text = f.readText()
            assertEquals(LinkType.OpenVPN, ProfileCheck.typeOf(text), f.name)
            assertNull(OpenVpnConf.problem(text), f.name)
            println("${f.name}: passes, ${OpenVpnConf.parse(text)!!.remotes.size} server line(s)")
        }
    }
}
