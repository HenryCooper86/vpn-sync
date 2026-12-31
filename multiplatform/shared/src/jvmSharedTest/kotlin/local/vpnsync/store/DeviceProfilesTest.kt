package local.vpnsync.store

import kotlin.test.Test
import kotlinx.coroutines.test.TestScope
import local.vpnsync.link.LinkType
import local.vpnsync.link.ProfileCheck
import local.vpnsync.link.TypedProfile
import local.vpnsync.model.CommandResult
import local.vpnsync.model.check

/** What one fetch of a device's files (vpn-export-profiles --device) gives, by type. */
class DeviceProfilesTest : StoreTest() {
    /** One entry of a tar file (ustar), padded to 512-byte blocks. */
    private fun entry(name: String, body: String): ByteArray {
        val h = ByteArray(512)
        fun put(s: String, at: Int) { s.toByteArray().forEachIndexed { i, b -> h[at + i] = b } }
        val n = body.toByteArray().size
        put(name, 0); put("%011o".format(n), 124); put("0", 156); put("ustar", 257)
        return h + body.toByteArray() + ByteArray((512 - n % 512) % 512)
    }

    private suspend fun TestScope.serverWith(vararg files: Pair<String, String>): Store {
        val tar = files.fold(ByteArray(0)) { a, (n, t) -> a + entry(n, t) } + ByteArray(1024)
        connector.respond = { command, _ -> if ("vpn-export-profiles --device" in command) CommandResult(0, tar, "") else null }
        return store().also { it.importExported(listOf(exported("Tokyo"))) }
    }

    @Test fun everyTypeIsFound() = storeTest {
        val s = serverWith("OpenVPN/pixel.ovpn" to "client", "WireGuard/pixel.conf" to "wg", "WireGuard/pixel-wireguard-qr.png" to "png",
            "Reality/pixel.txt" to "vless://", "Links/amneziawg/pixel.conf" to "awg", "Links/amneziawg/pixel-qr.png" to "png",
            "Links/hysteria2/pixel.txt" to "hysteria2://")
        // (a link's file with no link in it is no profile)
        check("by type", s.deviceProfiles("Tokyo", "pixel").toList(), listOf(LinkType.WireGuard to "wg", LinkType.AmneziaWG to "awg", LinkType.OpenVPN to "client"))
        check("WireGuard alone", s.wireGuardProfile("Tokyo", "pixel"), "wg")
    }

    @Test fun aDeviceWithoutWireGuard() = storeTest {
        val s = serverWith("OpenVPN/pixel.ovpn" to "client", "Links/amneziawg/pixel.conf" to "awg")
        check("the two others", s.deviceProfiles("Tokyo", "pixel"), mapOf(LinkType.AmneziaWG to "awg", LinkType.OpenVPN to "client"))
        check("no WireGuard", s.wireGuardProfile("Tokyo", "pixel"), null)
    }

    @Test fun otherDevicesAreLeftOut() = storeTest {
        val s = serverWith("WireGuard/tv.conf" to "tv", "WireGuard/pixel2.conf" to "pixel2", "Links/amneziawg/tv.conf" to "awg-tv",
            "Links/other/pixel.conf" to "other add-on's", "OpenVPN/tv.ovpn" to "client", "OpenVPN/pixel2.ovpn" to "client", "Links/other/pixel.ovpn" to "client")
        check("nothing of pixel's", s.deviceProfiles("Tokyo", "pixel"), emptyMap<LinkType, String>())
    }

    @Test fun theLinksAreFound() = storeTest {
        val s = serverWith("Reality/pixel.txt" to "vless://id@203.0.113.7:443#pixel", "Reality/pixel-reality-qr.png" to "png",
            "Links/hysteria2/pixel.txt" to "hysteria2://p@203.0.113.7:8444/#pixel", "Links/shadowsocks/pixel.txt" to "ss://u@203.0.113.7:8388#pixel",
            "Links/reality-xhttp/pixel.txt" to "vless://id@203.0.113.7:8448#pixel", "Links/tuic/pixel.txt" to "tuic://x@203.0.113.7:8443#pixel",
            "Reality/pixel2.txt" to "vless://id@203.0.113.7:443#pixel2", "Links/hysteria2/tv.txt" to "hysteria2://p@203.0.113.7:8444/#tv",
            "WireGuard/pixel.conf" to "wg")
        // (one the app can't read is listed all the same: it is there, and is said to be one that can't be used)
        check("by type", s.deviceProfiles("Tokyo", "pixel").keys.toList(),
            listOf(LinkType.WireGuard, LinkType.Reality, LinkType.Hysteria2, LinkType.Shadowsocks))
        check("the link", s.deviceProfiles("Tokyo", "pixel")[LinkType.Reality], "vless://id@203.0.113.7:443#pixel")
    }

    @Test fun aLinkFileWithoutALinkIsNone() = storeTest {
        val s = serverWith("Reality/pixel.txt" to "vless://", "Links/hysteria2/pixel.txt" to "", "Links/shadowsocks/pixel.txt" to "vless://a@b:1")
        check("nothing", s.deviceProfiles("Tokyo", "pixel"), emptyMap<LinkType, String>())
    }

    @Test fun theSampleHasMoreThanOne() = storeTest {
        val s = store(demo = true)
        val all = s.deviceProfiles("Tokyo", "alex-iphone")
        check("on Tokyo", all.keys.toList(), listOf(LinkType.WireGuard, LinkType.AmneziaWG, LinkType.OpenVPN))
        // (each is one that the app takes)
        for ((type, text) in all) check(type.id, ProfileCheck.problem(TypedProfile(type, text)), null)
    }
}
