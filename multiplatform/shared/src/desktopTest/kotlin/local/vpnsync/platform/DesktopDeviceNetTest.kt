package local.vpnsync.platform

import java.io.File
import java.net.InetSocketAddress
import java.net.Proxy
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import local.vpnsync.probe.SystemProxy
import local.vpnsync.model.Protection.Resolver
import local.vpnsync.model.Protection.Resolver.Side

/** What "Am I Protected?" reads on a computer: resolver files, resolvectl, the adapters' names, the proxy. */
class DesktopDeviceNetTest {
    private fun root(vararg files: Pair<String, String>): File = Files.createTempDirectory("vpnsync-root").toFile().also { r ->
        for ((path, text) in files) File(r, path).apply { parentFile.mkdirs() }.writeText(text)
    }

    @Test fun resolvConf() {
        assertEquals(
            listOf("127.0.0.53", "fe80::1%2", "192.168.1.1"),
            DesktopDeviceNet.nameservers("# made by hand\nnameserver 127.0.0.53\noptions edns0\nsearch lan\nnameserver fe80::1%2\nnameserver\t192.168.1.1\nnameserver dns.lan\n"),
        )
    }

    private val dns = "Global:\nLink 2 (eth0): 192.168.1.1\n                2001:db8::53\nLink 5 (tokyo): 10.7.0.1#dns.lan\nLink 6 (docker0):\n"

    @Test fun resolvectl() {
        // a link that takes every name has them all
        assertEquals(listOf("tokyo" to "10.7.0.1"), DesktopDeviceNet.asked(dns, "Global:\nLink 2 (eth0): lan\nLink 5 (tokyo): ~.\n", ""))
        // else every default route's servers are asked
        assertEquals(
            listOf("eth0" to "192.168.1.1", "eth0" to "2001:db8::53"),
            DesktopDeviceNet.asked(dns, "Global:\nLink 2 (eth0): lan\n", "Link 2 (eth0): yes\nLink 5 (tokyo): no\n"),
        )
    }

    /** systemd-resolved's stub: resolvectl says which link's server is asked, and a WireGuard link has any name. */
    @Test fun theStub() {
        val r = root("etc/resolv.conf" to "nameserver 127.0.0.53\n", "sys/class/net/tokyo/uevent" to "DEVTYPE=wireguard\nINTERFACE=tokyo\n")
        var domain = "Link 5 (tokyo): ~.\n"
        val net = DesktopDeviceNet("linux", emptyMap(), r) { cmd ->
            when (cmd[1]) { "dns" -> dns; "domain" -> domain; else -> "" }
        }
        assertEquals(listOf("10.7.0.1 inside"), net.resolvers().map { "${it.address} ${it.side}" })
        domain = ""
        assertTrue(net.resolvers().any { it.address == "192.168.1.1" && it.side.name == "outside" })
    }

    @Test fun interfaces() {
        val r = root("sys/class/net/office/tun_flags" to "0x1001", "sys/class/net/eth0/uevent" to "INTERFACE=eth0\n")
        val net = DesktopDeviceNet("linux", emptyMap(), r) { null }
        assertEquals(listOf(true, true, true, false, false), listOf("wg0", "tun3", "office", "eth0", "wlan0").map { net.tunnelNamed(it) })
        for (d in listOf("WireGuard Tunnel", "Wintun Userspace Tunnel", "TAP-Windows Adapter V9", "OpenVPN Data Channel Offload", "sing-tun Tunnel")) assertTrue(DesktopDeviceNet.windowsTunnel(d), d)
        for (d in listOf("Intel(R) Wi-Fi 6 AX201 160MHz", "Realtek PCIe GbE Family Controller", "WAN Miniport (PPPOE)", "Hyper-V Virtual Ethernet Adapter")) assertFalse(DesktopDeviceNet.windowsTunnel(d), d)
    }

    @Test fun windowsMayAskAnotherAdaptersServers() {
        val vpn = listOf(Resolver("10.7.0.1", Side.inside))
        val wifi = listOf(Resolver("192.168.1.1", Side.outside))
        assertEquals(vpn, DesktopDeviceNet.windowsAsked(vpn, wifi, "WireGuard Tunnel"))
        assertEquals(emptyList(), DesktopDeviceNet.windowsAsked(vpn, wifi, "TAP-Windows Adapter V9"))
        assertEquals(vpn, DesktopDeviceNet.windowsAsked(vpn, emptyList(), "TAP-Windows Adapter V9"))
        assertEquals(wifi, DesktopDeviceNet.windowsAsked(wifi, wifi, "Intel(R) Wi-Fi 6 AX201 160MHz"))
    }

    @Test fun windowsServersAndProxy() {
        assertEquals(listOf("10.7.0.1", "2001:db8::53"), DesktopDeviceNet.windowsServers("10.7.0.1\r\nfec0:0:0:ffff::1\r\n2001:db8::53\r\n\r\n"))
        val key = "HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings\r\n"
        assertNull(DesktopDeviceNet.windowsProxy("$key    ProxyEnable    REG_DWORD    0x0\r\n    ProxyServer    REG_SZ    127.0.0.1:7890\r\n"))
        val on = DesktopDeviceNet.windowsProxy("$key    ProxyEnable    REG_DWORD    0x1\r\n    ProxyServer    REG_SZ    http=127.0.0.1:7890;https=127.0.0.1:7891\r\n")
        assertEquals(SystemProxy(Proxy(Proxy.Type.HTTP, InetSocketAddress("127.0.0.1", 7891))), on)
        assertEquals(SystemProxy(), DesktopDeviceNet.windowsProxy("$key    AutoConfigURL    REG_SZ    http://proxy.lan/p.pac\r\n"))
    }

    @Test fun linuxProxy() {
        assertNull(DesktopDeviceNet.envProxy(mapOf("no_proxy" to "localhost")))
        assertEquals(
            SystemProxy(Proxy(Proxy.Type.SOCKS, InetSocketAddress("127.0.0.1", 1080))),
            DesktopDeviceNet.envProxy(mapOf("ALL_PROXY" to "socks5://user:pw@127.0.0.1:1080/")),
        )
        val manual = DesktopDeviceNet("linux", emptyMap(), root()) { c ->
            when (c.drop(2).joinToString(" ")) {
                "org.gnome.system.proxy mode" -> "'manual'\n"
                "org.gnome.system.proxy.https host" -> "'127.0.0.1'\n"
                "org.gnome.system.proxy.https port" -> "7890\n"
                else -> null
            }
        }
        assertEquals(SystemProxy(Proxy(Proxy.Type.HTTP, InetSocketAddress("127.0.0.1", 7890))), manual.proxy())
        assertNull(DesktopDeviceNet("linux", emptyMap(), root()) { null }.proxy())
    }
}
