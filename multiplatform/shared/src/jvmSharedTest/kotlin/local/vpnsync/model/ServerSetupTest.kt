package local.vpnsync.model

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

/** Setting a server up: what the probe says, the choices and their checks, and the install command (vpn-sync server probe / install). */
class ServerSetupTest : ModelTest() {
    private val probeText = """
        OS=Ubuntu 24.04.1 LTS
        OPENVPN=none
        WIREGUARD=none
        REALITY=none
        TOOLS=none
        PKG=apt
        PUBLIC_IP=203.0.113.9
    """.trimIndent()
    private val fresh = SetupProbe.parse(probeText)!!

    private fun probe(vararg change: Pair<String, String>): SetupProbe {
        val kv = probeText.lines().associate { it.substringBefore("=") to it.substringAfter("=") }.toMutableMap()
        for ((k, v) in change) kv[k] = v
        return SetupProbe.parse(kv.entries.joinToString("\n") { "${it.key}=${it.value}" })!!
    }

    /** The script the command runs, from its source: the text between the quotes, with its '"'"' made a quote. */
    @Test fun theProbeScriptIsTheCommands() {
        val src = File(repoRoot, "vpn-sync").readText()
        val start = src.indexOf("PROBE_SCRIPT='") + "PROBE_SCRIPT='".length
        val end = src.indexOf("'\n\nserver_probe()")
        val script = src.substring(start, end).replace("'\"'\"'", "'")
        assertEquals(script, SETUP_PROBE_SCRIPT)
    }

    @Test fun readsWhatTheProbeFinds() {
        check("a fresh server", fresh, SetupProbe("Ubuntu 24.04.1 LTS", null, null, null, false, "apt", "203.0.113.9"))
        val p = probe("OPENVPN" to "udp 1194", "WIREGUARD" to "udp 51820", "REALITY" to "tcp 443", "TOOLS" to "installed", "PKG" to "dnf")
        check("OpenVPN, WireGuard and Reality", listOf(p.openvpn, p.wireguard, p.reality), listOf(Listen("udp", 1194), Listen("udp", 51820), Listen("tcp", 443)))
        check("the tools and the system", listOf(p.tools, p.supported, p.fresh), listOf(true, true, false))
        check("tcp-server is tcp", probe("OPENVPN" to "tcp 443").openvpn, Listen("tcp", 443))
        check("a port it couldn't read", probe("OPENVPN" to "udp ").openvpn, Listen("udp", null))
        check("not a port", probe("OPENVPN" to "udp 99999").openvpn, Listen("udp", null))
        check("an unsupported system", probe("PKG" to "unsupported").supported, false)
        check("no public IP", probe("PUBLIC_IP" to "").publicIP, null)
        check("the answer of something else", SetupProbe.parse("hello\nworld"), null)
        check("text printed before the answer is skipped", SetupProbe.parse("Welcome\n$probeText")?.os, "Ubuntu 24.04.1 LTS")
    }

    @Test fun aFreshServerStartsWithTheMacsChoices() {
        val c = SetupChoices.defaults(fresh)
        check("OpenVPN on UDP 1194 (Reality is on TCP 443)", listOf(c.openvpn, c.openvpnProto, c.openvpnPort), listOf(true, "udp", "1194"))
        check("WireGuard on UDP 443", listOf(c.wireguard, c.wireguardPort), listOf(true, "443"))
        check("Reality on TCP 443", listOf(c.reality, c.realityPort), listOf(true, "443"))
        check("DNS 3 and the first device", listOf(c.dns, c.client), listOf(3, "client"))
        check("nothing wrong", c.problem(fresh), null)
        check("what the installer is told", c.arguments(fresh),
            listOf("--dns", "3", "--client", "client", "--openvpn-proto", "udp", "--openvpn-port", "1194", "--wireguard-port", "443", "--reality", "--reality-port", "443"))
        check("the ports to open", c.ports(fresh), listOf(ServerPort("openvpn", "udp", 1194), ServerPort("wireguard", "udp", 443), ServerPort("reality", "tcp", 443)))
        check("without Reality OpenVPN goes to TCP 443", c.copy(reality = false).placed(fresh).let { listOf(it.openvpnProto, it.openvpnPort) }, listOf("tcp", "443"))
        check("and back", c.copy(reality = false).placed(fresh).copy(reality = true).placed(fresh).let { listOf(it.openvpnProto, it.openvpnPort) }, listOf("udp", "1194"))
        check("a port that was typed stays", c.copy(reality = false, openvpnProto = "udp", openvpnPort = "5000").placed(fresh).openvpnPort, "5000")
    }

    @Test fun installedVPNsAreKept() {
        val p = probe("OPENVPN" to "tcp 443", "WIREGUARD" to "udp 51820", "TOOLS" to "installed")
        val c = SetupChoices.defaults(p)
        check("nothing to install", listOf(c.openvpn, c.wireguard, c.reality), listOf(false, false, false))
        check("so only the tools: the server keeps its DNS, no device is made", c.arguments(p), emptyList<String>())
        check("no device", c.installsAnything(p), false)
        check("a DNS that was picked goes (for new devices)", c.copy(dns = 5, dnsChosen = true).arguments(p), listOf("--dns", "5"))
        check("a name isn't checked or sent then", c.copy(client = "bad name!").let { it.problem(p) to it.arguments(p) }, null to emptyList<String>())
        check("and the ports are theirs", c.ports(p), listOf(ServerPort("openvpn", "tcp", 443), ServerPort("wireguard", "udp", 51820)))
        // Reality next to an OpenVPN on TCP 443 goes to 8443
        val r = c.copy(reality = true).placed(p)
        check("Reality leaves TCP 443 to OpenVPN", r.realityPort, "8443")
        check("and asks for it, and nothing else", r.arguments(p), listOf("--reality", "--reality-port", "8443"))
        check("Reality makes no first device", r.installsVPN(p), false)
        check("an OpenVPN on UDP lets Reality have TCP 443", SetupChoices(reality = true, realityPort = "8443").placed(probe("OPENVPN" to "udp 1194")).realityPort, "443")
        // OpenVPN there, WireGuard not: only WireGuard is asked for, and OpenVPN isn't mentioned
        val half = probe("OPENVPN" to "udp 1194")
        check("WireGuard alone, with its DNS and first device", SetupChoices.defaults(half).copy(reality = false).arguments(half), listOf("--dns", "3", "--client", "client", "--wireguard-port", "443"))
        check("WireGuard left out too: only that", SetupChoices.defaults(half).copy(reality = false, wireguard = false).arguments(half), listOf("--no-wireguard"))
        check("Reality that's there is kept", SetupChoices.defaults(probe("REALITY" to "tcp 443")).reality, false)
    }

    @Test fun theSameChecksAsTheMacs() {
        val c = SetupChoices.defaults(fresh)
        fun says(x: SetupChoices) = x.problem(fresh)
        check("a port out of range", says(c.copy(openvpnPort = "70000")), "OpenVPN port must be 1–65535.")
        check("no port", says(c.copy(openvpnPort = "")), "OpenVPN port must be 1–65535.")
        check("zero", says(c.copy(wireguardPort = "0")), "WireGuard port must be 1–65535.")
        check("not a number", says(c.copy(wireguardPort = "4 4")), "WireGuard port must be 1–65535.")
        check("a sign", says(c.copy(wireguardPort = "+443")), "WireGuard port must be 1–65535.")
        check("OpenVPN and WireGuard on one UDP port", says(c.copy(openvpnPort = "443", wireguardPort = "443")), "OpenVPN (UDP) and WireGuard can't share a UDP port.")
        check("0443 is 443", says(c.copy(openvpnPort = "0443", wireguardPort = "443")), "OpenVPN (UDP) and WireGuard can't share a UDP port.")
        check("OpenVPN on TCP 22", says(c.copy(reality = false, openvpnProto = "tcp", openvpnPort = "22")), "TCP 22 is SSH's port.")
        check("UDP 22 is fine", says(c.copy(openvpnPort = "22")), null)
        check("Reality on TCP 22", says(c.copy(realityPort = "22")), "TCP 22 is SSH's port.")
        check("Reality out of range", says(c.copy(realityPort = "65536")), "Reality port must be 1–65535.")
        check("Reality on OpenVPN's TCP port", says(c.copy(openvpnProto = "tcp", openvpnPort = "8443", realityPort = "8443")), "OpenVPN already uses TCP 8443; pick another Reality port.")
        check("a device name that isn't one", says(c.copy(client = "a b")), "First device name: 1–15 letters, numbers, - or _.")
        check("one that starts with a dash", says(c.copy(client = "-x")), "First device name: 1–15 letters, numbers, - or _.")
        check("one that's too long", says(c.copy(client = "a".repeat(16))), "First device name: 1–15 letters, numbers, - or _.")
        check("one with a quote or a semicolon", listOf(says(c.copy(client = "x;y")), says(c.copy(client = "x'y"))), List(2) { "First device name: 1–15 letters, numbers, - or _." })
        check("none of them", says(c.copy(openvpn = false, wireguard = false)), "Choose at least one VPN to install.")
        check("Reality alone doesn't need them", says(c.copy(openvpn = false, wireguard = false)), "Choose at least one VPN to install.")
        // a clash with what is installed
        val p = probe("OPENVPN" to "udp 51820")
        check("WireGuard on the UDP port of the installed OpenVPN", SetupChoices.defaults(p).copy(wireguardPort = "51820", reality = false).problem(p), "OpenVPN (UDP) and WireGuard can't share a UDP port.")
        // an installed VPN isn't checked for its own port, and nothing is checked of a VPN that isn't going to be installed
        check("a VPN left out has no port to check", c.copy(openvpn = false, openvpnPort = "x").problem(fresh), null)
        check("a name isn't checked when no device is made", SetupChoices.defaults(probe("OPENVPN" to "udp 1194", "WIREGUARD" to "udp 51820")).copy(client = "bad name!").problem(probe("OPENVPN" to "udp 1194", "WIREGUARD" to "udp 51820")), null)
        assertFailsWith<IllegalArgumentException> { c.copy(client = "x;y").arguments(fresh) }
        assertFailsWith<IllegalArgumentException> { c.copy(openvpnPort = "99999").arguments(fresh) }
    }

    @Test fun theInstallerRunsOnTheServerByItself() {
        val id = "0123456789abcdef"
        val script = SetupCommand.start(id, listOf("--dns", "3", "--client", "phone", "--no-openvpn"))
        assertTrue(script.contains("""bash "${'$'}d/bundle/install.sh" --dns 3 --client phone --no-openvpn </dev/null >>"${'$'}d/log" 2>&1"""), "the installer, its output in the log")
        assertTrue(script.contains("d=/var/lib/vpn-sync-setup/$id"), "in a folder of its own")
        assertTrue(script.contains("mkdir -p -m 700 \"${'$'}base\" && chown 0:0 \"${'$'}base\" && chmod 700 \"${'$'}base\""), "that only root can read")
        assertTrue(script.contains("setsid bash \"${'$'}d/run\"") && script.contains("nohup bash \"${'$'}d/run\""), "in a session of its own, or without setsid with nohup")
        assertTrue(script.contains("echo \"STARTED $id\""), "it says so")
        check("the upload, as the login's user", SetupCommand.upload(id), "mkdir -m 700 /tmp/vpn-sync-bundle-$id && tar xzf - -C /tmp/vpn-sync-bundle-$id")
        check("following, as root", SetupCommand.follow("sudo -n ", id, 12), "sudo -n bash /var/lib/vpn-sync-setup/$id/follow 12")
        check("the end", SetupCommand.finish(id), "rm -rf /var/lib/vpn-sync-setup/$id")
        for (bad in listOf("x;y", "x y", "\$(id)", "`id`", "a'b", "a\nb", "")) {
            assertFailsWith<IllegalArgumentException>("[$bad]") { SetupCommand.start(id, listOf(bad)) }
        }
        for (bad in listOf("../x", "0123", "0123456789ABCDEF", "0123456789abcdef; id")) {
            assertFailsWith<IllegalArgumentException>("[$bad]") { SetupCommand.follow("", bad, 0) }
        }
        val ids = List(50) { SetupCommand.newId() }
        check("names of their own", ids.all { Regex("[0-9a-f]{16}").matches(it) } to ids.toSet().size, true to 50)
        check("the follower's lines", listOf("|==> a", "|", "=RC 0", "=RC 100", "=GONE", "=RC x", "other").map { SetupCommand.Followed.parse(it) },
            listOf(SetupCommand.Followed.Line("==> a"), SetupCommand.Followed.Line(""), SetupCommand.Followed.Ended(0), SetupCommand.Followed.Ended(100),
                SetupCommand.Followed.Gone, null, null))
        // what the command checks of its options is what the app checks
        val src = File(repoRoot, "vpn-sync").readText()
        assertTrue(src.contains("""[[ "${'$'}{2:-}" =~ ^[A-Za-z0-9_][A-Za-z0-9_-]{0,14}${'$'} ]]"""), "the command's name check")
        assertTrue(src.contains("tools) [ \$# -eq 2 ] || die \"\$use\"; server_install \"\$name\" --no-openvpn --no-wireguard; return ;;"), "update tools")
    }

    @Test fun missingToolsAreToldFromTheServersWords() {
        check("root: no such file", SetupCommand.missingTools(SSHError.Command(127, "bash: /usr/local/sbin/vpn-status: No such file or directory")), true)
        check("sudo: not found", SetupCommand.missingTools(SSHError.Command(1, "sudo: /usr/local/sbin/vpn-status: command not found")), true)
        check("another error", SetupCommand.missingTools(SSHError.Command(1, "disk full")), false)
        check("a closed connection", SetupCommand.missingTools(SSHError.Closed), false)
    }
}
