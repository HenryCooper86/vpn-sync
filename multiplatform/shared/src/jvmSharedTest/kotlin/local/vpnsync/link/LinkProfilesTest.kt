package local.vpnsync.link

import local.vpnsync.tv.WireGuardConf
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/** The links as profiles: what [ProfileCheck] says of them. */
class LinkProfilesTest {
    private val links = listOf(
        LinkType.Reality to realityLink(), LinkType.Hysteria2 to hysteriaLink(), LinkType.Shadowsocks to shadowsocksLink(),
    )

    @Test fun theThreeLinksAreKnown() {
        for ((type, link) in links) {
            assertEquals(type, ProfileCheck.typeOf("$link\n"))
            assertNull(ProfileCheck.problem(TypedProfile(type, link)))
            assertNull(ProfileCheck.problemFromOutside(TypedProfile(type, link)))
        }
        assertEquals("203.0.113.7:8444", ProfileCheck.endpoint(TypedProfile(LinkType.Hysteria2, hysteriaLink(hop = "20000-20199"))))
        assertEquals("[2001:db8::7]:443", ProfileCheck.endpoint(TypedProfile(LinkType.Reality, realityLink("[2001:db8::7]"))))
        // one type's link isn't another's
        assertEquals(WireGuardConf.Problem.NotAProfile, ProfileCheck.problem(TypedProfile(LinkType.Shadowsocks, realityLink())))
        assertNull(ProfileCheck.endpoint(TypedProfile(LinkType.Shadowsocks, realityLink())))
    }

    @Test fun aLinkWithoutAPinIsSaidSo() {
        val p = TypedProfile(LinkType.Hysteria2, hysteriaLink(pin = ""))
        assertEquals(LinkType.Hysteria2, ProfileCheck.typeOf(p.text))
        assertEquals(WireGuardConf.Problem.NoPin, ProfileCheck.problem(p))
        assertEquals(WireGuardConf.Problem.NoPin, ProfileCheck.problemFromOutside(p))
    }

    @Test fun aPrivateAddressIsRefused() {
        for (host in listOf("192.168.1.10", "10.0.0.1", "127.0.0.1", "169.254.0.1", "0.0.0.0", "[::1]", "[fe80::1]", "[fd00::1]", "a.localhost")) {
            for ((type, link) in listOf(LinkType.Reality to realityLink(host), LinkType.Hysteria2 to hysteriaLink(host),
                LinkType.Shadowsocks to shadowsocksLink(host))) {
                // from the device's own server it may be one at home; sent by someone else it isn't taken
                assertNull(ProfileCheck.problem(TypedProfile(type, link)), "$type $host")
                assertEquals(WireGuardConf.Problem.NotAProfile, ProfileCheck.problemFromOutside(TypedProfile(type, link)), "$type $host")
            }
        }
    }
}
