package local.vpnsync.link

import local.vpnsync.tv.WireGuardConf
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

class ProfileCheckTest {
    private val wg = "[Interface]\nPrivateKey = $PRIVATE\nAddress = 10.7.0.2/24\nDNS = 1.1.1.1\n\n" +
        "[Peer]\nPublicKey = $PUBLIC\nPresharedKey = $PSK\nAllowedIPs = 0.0.0.0/0, ::/0\nEndpoint = 203.0.113.7:443\nPersistentKeepalive = 25\n"
    private fun wireGuard(text: String) = ProfileCheck.problem(TypedProfile(LinkType.WireGuard, text))
    private fun amnezia(text: String) = ProfileCheck.problem(TypedProfile(LinkType.AmneziaWG, text))

    @Test fun plainWireGuardIsWireGuard() {
        assertEquals(LinkType.WireGuard, ProfileCheck.typeOf(wg))
        assertNull(wireGuard(wg))
        assertEquals("203.0.113.7:443", ProfileCheck.endpoint(TypedProfile(LinkType.WireGuard, wg)))
        // Windows's line endings, and a comment
        assertEquals(LinkType.WireGuard, ProfileCheck.typeOf(("# Jc = 5\n$wg").replace("\n", "\r\n")))
    }

    @Test fun bothDisguisesAreAmneziaWg() {
        for (s in listOf(STANDARD, STRONGER)) {
            val p = awgProfile(s)
            assertEquals(LinkType.AmneziaWG, ProfileCheck.typeOf(p))
            assertNull(amnezia(p))
            assertEquals("203.0.113.7:51821", ProfileCheck.endpoint(TypedProfile(LinkType.AmneziaWG, p)))
            // never taken for WireGuard: its parser and core don't know the disguise
            assertEquals(WireGuardConf.Problem.Disguised, wireGuard(p))
        }
    }

    @Test fun whatIsNotAProfileHasNoType() {
        for (t in listOf("", "hello", "vless://id@203.0.113.7:443?security=reality#tv", "client\ndev tun\n", "[Interface]\nPrivateKey = x\n")) {
            assertNull(ProfileCheck.typeOf(t), t)
        }
    }

    @Test fun aHostileProfileIsRefused() {
        assertEquals(WireGuardConf.Problem.Programs, amnezia(awgProfile(STANDARD + "PostUp = rm -rf /\n")))
        assertEquals(WireGuardConf.Problem.Programs, amnezia(awgProfile() + "PreDown = x\n"))
        assertEquals(WireGuardConf.Problem.NotAProfile, amnezia(awgProfile(STANDARD + "IncludedApplications = a.b\n")))
        assertEquals(WireGuardConf.Problem.NotAProfile, amnezia(awgProfile() + "[Other]\n"))
        assertEquals(WireGuardConf.Problem.NotAProfile, amnezia(awgProfile("Jc = 100000\n")))
        assertEquals(WireGuardConf.Problem.NotWhole, amnezia(awgProfile().replace(PRIVATE, "x")))
    }

    @Test fun openVpnIsOpenVpn() {
        val p = ovpnProfile()
        assertEquals(LinkType.OpenVPN, ProfileCheck.typeOf(p))
        assertNull(ProfileCheck.problem(TypedProfile(LinkType.OpenVPN, p)))
        assertNull(ProfileCheck.problemFromOutside(TypedProfile(LinkType.OpenVPN, p)))
        assertEquals("203.0.113.9:1194", ProfileCheck.endpoint(TypedProfile(LinkType.OpenVPN, p)))
        assertEquals("[2001:db8::7]:1194",
            ProfileCheck.endpoint(TypedProfile(LinkType.OpenVPN, ovpnProfile("remote 2001:db8::7 1194\n"))))
        // never taken for one of the others
        assertEquals(WireGuardConf.Problem.NotAProfile, wireGuard(p))
        assertEquals(WireGuardConf.Problem.NotAProfile, amnezia(p))
        // nor one of the others for it
        for (t in listOf(wg, awgProfile())) assertEquals(WireGuardConf.Problem.NotAProfile, ProfileCheck.problem(TypedProfile(LinkType.OpenVPN, t)))
    }

    @Test fun aHostileOpenVpnProfileIsStillToldAsOne() {
        for (p in listOf(ovpnProfile().replace("verb 3", "up /bin/sh"), ovpnProfile().replace("\n", "\r\n"), "\uFEFF" + ovpnProfile())) {
            assertEquals(LinkType.OpenVPN, ProfileCheck.typeOf(p))
            assertNotNull(ProfileCheck.problem(TypedProfile(LinkType.OpenVPN, p)))
            assertNull(ProfileCheck.endpoint(TypedProfile(LinkType.OpenVPN, p)))
        }
    }

    @Test fun anOpenVpnProfileFromOutsideNamesOnlyPublicServers() {
        fun outside(remotes: String) = ProfileCheck.problemFromOutside(TypedProfile(LinkType.OpenVPN, ovpnProfile(remotes)))
        for (h in listOf("10.0.0.1", "127.0.0.1", "192.168.1.1", "169.254.1.1", "100.64.0.1", "0.0.0.0", "::1", "fe80::1", "fd00::1",
            "::ffff:10.0.0.1", "server.localhost", "a.localdomain")) {
            val first = "remote $h 1194\n"
            val second = "remote 203.0.113.9 1194\nremote $h 443 tcp\n"
            for (r in listOf(first, second)) {
                assertEquals(WireGuardConf.Problem.NotAProfile, outside(r), r)
                // (from this device's own server it may be: a server at home)
                assertNull(ProfileCheck.problem(TypedProfile(LinkType.OpenVPN, ovpnProfile(r))), r)
            }
        }
        assertNull(outside("remote vpn.example.org 1194\n"))
        assertNull(outside("remote 2600:1f18::5 1194\n"))
    }

    @Test fun theOtherTypesAreNotKnownYet() {
        for (t in listOf(LinkType.Reality, LinkType.Hysteria2, LinkType.Shadowsocks, LinkType.OpenVPN)) {
            assertEquals(WireGuardConf.Problem.NotAProfile, ProfileCheck.problem(TypedProfile(t, wg)))
            assertNull(ProfileCheck.endpoint(TypedProfile(t, wg)))
        }
    }

    @Test fun aTypedProfilePrintsOnlyItsType() {
        assertEquals("TypedProfile(amneziawg)", TypedProfile(LinkType.AmneziaWG, awgProfile(STRONGER)).toString())
        assertEquals("[TypedProfile(wireguard)]", listOf(TypedProfile(LinkType.WireGuard, wg)).toString())
    }
}
