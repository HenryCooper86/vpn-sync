package local.vpnsync.link

import local.vpnsync.tv.WireGuardConf
import kotlin.test.Test
import kotlin.test.assertEquals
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
