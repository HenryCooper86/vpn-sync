package local.vpnsync.link

import java.io.File
import java.net.InetAddress
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import local.vpnsync.model.repoRoot

/** What Android and the library are given for a profile. The keys are made up. */
class TunSpecTest {
    private val key = "qO51gRFkFWFlatZeVWisB0+LpcHQ7ftTx3Bc9yT9OXo="
    private fun conf(own: String = "", routes: String = "0.0.0.0/0, ::/0", server: String = "203.0.113.7:51820") =
        "[Interface]\nAddress = 10.66.0.2/32, fd66::2/128\nDNS = 1.1.1.1, fd66::1, home.example\nPrivateKey = $key\n$own\n" +
            "[Peer]\nPublicKey = ThuCEfnDZGoSuROwQRzS82zVD3LjGCHPDvNJ2hZ4jWM=\nAllowedIPs = $routes\nEndpoint = $server\nPersistentKeepalive = 25\n"

    private fun ready(text: String, type: LinkType = LinkType.WireGuard, options: LinkOptions = LinkOptions(), gone: Set<String> = emptySet()) =
        ready(TypedProfile(type, text), options, "me") { it !in gone }
    private fun net(s: String) = TunSpec.Net(InetAddress.getByName(s.substringBefore('/')), s.substringAfter('/').toInt())

    @Test fun theTunIsAsTheProfileSays() {
        val t = ready(conf("MTU = 1412")).tun
        assertEquals(listOf(net("10.66.0.2/32"), net("fd66::2/128")), t.addresses)
        assertEquals(listOf(net("0.0.0.0/0"), net("::/0")), t.routes)
        assertEquals(listOf("1.1.1.1", "fd66::1").map { InetAddress.getByName(it) }, t.dns)
        assertEquals(listOf("home.example"), t.search)
        assertEquals(1412, t.mtu)
        assertEquals(LinkProfile.Apps(emptyList(), emptyList()), t.apps)
        assertEquals(1280, ready(conf()).tun.mtu)
    }

    @Test fun whatTheVpnCannotTakeIsBlockedWhenEverythingIsToUseIt() {
        assertFalse(ready(conf()).tun.besides)
        assertFalse(ready(conf(routes = "0.0.0.0/0")).tun.besides)          // (IPv6 has no way out then)
        assertTrue(ready(conf(routes = "10.66.0.0/24")).tun.besides)
    }

    @Test fun theChosenAppsAreInTheTun() {
        assertEquals(LinkProfile.Apps(listOf("me", "org.a"), emptyList()), ready(conf(), options = LinkOptions(only = setOf("org.a", "org.gone")), gone = setOf("org.gone")).tun.apps)
        assertEquals(LinkProfile.Apps(emptyList(), listOf("org.a")), ready(conf(), options = LinkOptions(except = setOf("org.a", "me"))).tun.apps)
        // (for cores without a WireGuard profile)
        assertNull(LinkProfile.chosenApps(LinkOptions(), "me") { true })
        assertEquals(LinkProfile.Apps(emptyList(), emptyList()), LinkProfile.chosenApps(LinkOptions(only = setOf("org.gone")), "me") { false })
    }

    @Test fun wireGuardGetsItsSettingsAsTheyAre() {
        val r = ready(conf())
        assertEquals(1, r.kind)
        assertEquals(listOf("private_key", "replace_peers", "public_key", "allowed_ip", "allowed_ip", "endpoint", "persistent_keepalive_interval"),
            r.settings.trimEnd('\n').lines().map { it.substringBefore('=') })
        assertTrue("\nendpoint=203.0.113.7:51820\n" in r.settings)
        assertTrue(r.settings.endsWith("\n"))
    }

    @Test fun theDisguiseComesRightAfterTheKey() {
        val confs = File(repoRoot, "androidtunnel/testdata/amneziawg").listFiles { f -> f.extension == "conf" }.orEmpty()
        assertEquals(3, confs.size)
        for (f in confs) {
            val r = ready(f.readText(), LinkType.AmneziaWG, LinkOptions(only = setOf("org.a")))
            val disguise = File(f.path.replace(".conf", ".uapi")).readText().trim().lines()
            val lines = r.settings.lines()
            assertEquals(2, r.kind, f.name)
            assertTrue(lines[0].startsWith("private_key="), f.name)
            assertEquals(disguise, lines.subList(1, 1 + disguise.size), f.name)
            // and without it, it's what WireGuard gets
            val plain = ready(assertNotNull(AmneziaConf.split(f.readText())).plain)
            assertEquals(plain.settings.lines(), lines.take(1) + lines.drop(1 + disguise.size), f.name)
            assertEquals(listOf("me", "org.a"), r.tun.apps.only, f.name)
        }
    }

    @Test fun whatCannotBeUsedIsRefusedAndNotQuoted() {
        fun why(text: String, type: LinkType) = assertFailsWith<LinkFailed> { ready(text, type) }.also { assertNull(it.cause) }.why
        assertEquals(LinkFailed.Why.Other, why(conf(), LinkType.Reality))
        assertEquals(LinkFailed.Why.Other, why(conf("Jc = 5000"), LinkType.AmneziaWG))
        assertEquals(LinkFailed.Why.Other, why(conf("Jc = 5"), LinkType.WireGuard))          // (the disguise isn't dropped silently)
        assertEquals(LinkFailed.Why.Other, why(conf().replace(key, "not-a-key"), LinkType.WireGuard))
        assertEquals(LinkFailed.Why.NoName, why(conf(server = "nowhere.invalid:51820"), LinkType.WireGuard))
        assertFalse("private" in ready(conf()).toString())
    }

    @Test fun codesAreReasons() {
        assertEquals(LinkFailed.Why.NoName, whyOf(-3))
        for (code in listOf(-1, -2, -4, -5, -6, -8, -9)) assertEquals(LinkFailed.Why.Other, whyOf(code), "$code")
    }
}
