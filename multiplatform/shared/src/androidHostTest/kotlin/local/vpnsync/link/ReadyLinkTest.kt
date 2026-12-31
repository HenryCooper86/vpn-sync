package local.vpnsync.link

import java.io.File
import java.net.InetAddress
import java.net.UnknownHostException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import local.vpnsync.model.repoRoot

/** What Android and the library are given for a server's link, and which address its name becomes. The keys are made up. */
class ReadyLinkTest {
    private val links = mapOf(LinkType.Reality to realityLink("home.example.org"), LinkType.Hysteria2 to hysteriaLink("home.example.org"),
        LinkType.Shadowsocks to shadowsocksLink("home.example.org"))

    /** [leads]: what the name leads to; none: it isn't found. */
    private fun ready(type: LinkType, text: String, vararg leads: String, options: LinkOptions = LinkOptions(), outside: Boolean = false) =
        ready(TypedProfile(type, text), options, "me", outside, lookUp = names(*leads)) { true }
    private fun names(vararg leads: String): (String) -> Array<InetAddress> = { name ->
        if (ShareLink.isAddress(name)) InetAddress.getAllByName(name)
        else if (leads.isEmpty()) throw UnknownHostException(name) else leads.map { InetAddress.getByName(it) }.toTypedArray()
    }
    private fun address(vararg leads: String, outside: Boolean = false) = addressOf("home.example.org", outside, names(*leads))

    @Test fun everyLinkGoesToXrayWithTheAddressItsNameLedTo() {
        for ((type, link) in links) {
            val r = ready(type, link, "198.51.100.9")
            assertEquals(3, r.kind, type.id)
            assertEquals(XrayConfig.config(TypedProfile(type, link), "198.51.100.9"), r.settings, type.id)
            assertFalse("home.example.org" in r.settings, type.id)
            assertEquals("Ready(3)", r.toString())
        }
    }

    @Test fun allOfIpv4AndIpv6GoesIn() {
        val t = ready(LinkType.Reality, links.getValue(LinkType.Reality), "198.51.100.9").tun
        fun net(a: String, prefix: Int) = TunSpec.Net(InetAddress.getByName(a), prefix)
        assertEquals(listOf(net("172.19.0.1", 30)), t.addresses)
        assertEquals(listOf(net("0.0.0.0", 0), net("::", 0)), t.routes)
        assertFalse(t.besides)          // (what has no way through is blocked)
        assertEquals(listOf("1.1.1.1", "8.8.8.8"), t.dns.map { it.hostAddress })
        assertEquals(emptyList(), t.search)
        assertEquals(LinkProfile.Apps(emptyList(), emptyList()), t.apps)
        // the same as the library is told
        assertTrue(""""mtu": ${t.mtu}""" in ready(LinkType.Reality, links.getValue(LinkType.Reality), "198.51.100.9").settings)
    }

    @Test fun theChosenAppsAreInTheTun() {
        for ((type, link) in links) {
            assertEquals(LinkProfile.Apps(listOf("me", "org.a"), emptyList()), ready(type, link, "198.51.100.9", options = LinkOptions(only = setOf("org.a"))).tun.apps)
            assertEquals(LinkProfile.Apps(emptyList(), listOf("org.a")), ready(type, link, "198.51.100.9", options = LinkOptions(except = setOf("org.a", "me"))).tun.apps)
        }
    }

    @Test fun ipv4ComesFirst() {
        assertEquals("198.51.100.9", address("2001:db8::9", "198.51.100.9"))
        assertEquals("2001:db8:0:0:0:0:0:9", address("2001:db8::9"))
        assertEquals("2001:db8:0:0:0:0:0:9", addressOf("2001:db8::9", false, names()))
        assertTrue(""""address": "2001:db8:0:0:0:0:0:9"""" in ready(LinkType.Reality, realityLink("[2001:db8::9]")).settings)
    }

    @Test fun whereNoServerCanBeIsNoAddress() {
        for (no in listOf("0.0.0.0", "::", "224.0.0.1", "ff02::1", "fe80::1")) assertNull(address(no), no)
        assertEquals("198.51.100.9", address("0.0.0.0", "fe80::1", "198.51.100.9"))
        assertNull(address())
    }

    // (a name can do what the check of a profile that arrives refuses in an address)
    @Test fun aNameFromOutsideDoesNotLeadIntoTheHomeNetwork() {
        for (home in listOf("192.168.1.1", "10.0.0.5", "172.16.0.1", "127.0.0.1", "169.254.1.1", "fd00::1", "::1")) {
            assertNull(address(home, outside = true), home)
            // a server at home is the person's own
            assertEquals(InetAddress.getByName(home).hostAddress, address(home), home)
            assertEquals("198.51.100.9", address(home, "198.51.100.9", outside = true), home)
        }
        for ((type, link) in links) {
            assertEquals(LinkFailed.Why.NoName, assertFailsWith<LinkFailed> { ready(type, link, "192.168.1.1", outside = true) }.why)
            assertEquals(3, ready(type, link, "192.168.1.1").kind)
            assertEquals(3, ready(type, link, "198.51.100.9", outside = true).kind)
        }
        assertEquals(LinkFailed.Why.Other, assertFailsWith<LinkFailed> { ready(LinkType.Reality, realityLink("192.168.1.1"), outside = true) }.why)
    }

    @Test fun whatCannotBeUsedIsRefusedAndNotQuoted() {
        fun why(type: LinkType, text: String, vararg leads: String) = assertFailsWith<LinkFailed> { ready(type, text, *leads) }.also {
            assertNull(it.cause); assertFalse(DEVICE_ID in it.toString())
        }.why
        for ((type, link) in links) assertEquals(LinkFailed.Why.NoName, why(type, link), type.id)
        assertEquals(LinkFailed.Why.Other, why(LinkType.Hysteria2, realityLink()))
        assertEquals(LinkFailed.Why.Other, why(LinkType.Reality, realityLink().replace("type=tcp", "type=xhttp")))
        assertEquals(LinkFailed.Why.Other, why(LinkType.Hysteria2, hysteriaLink(pin = "")))
        assertEquals(LinkFailed.Why.Other, why(LinkType.OpenVPN, "client"))
    }

    /**
     * A tunnel that is only quiet doesn't look like one without an answer: the library asks when nothing came for a while,
     * and again when that is lost, well within the time after which the model says No Answer.
     */
    @Test fun aQuietTunnelIsAskedInTime() {
        val go = File(repoRoot, "androidtunnel/core/xray_answered.go").readText()
        fun seconds(name: String) = Regex("""\b$name\s*= (?:(\d+) \* )?time\.Second""").find(go)!!.groupValues[1].ifEmpty { "1" }.toInt()
        val quiet = seconds("quiet"); val patience = seconds("patience"); val soonest = seconds("soonest")
        assertEquals(listOf(60, 5, 1), listOf(quiet, patience, soonest))
        // two name servers each time, and three times the patience from the second time on
        val third = quiet + 2 * patience + soonest + 2 * 3 * patience + 2 * soonest
        assertTrue((third + 2 * 3 * patience) * 1000L < LinkModel.STALE_MS, "three tries take $third s and one more")
    }
}
