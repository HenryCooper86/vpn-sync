package local.vpnsync.link

import java.io.File
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import local.vpnsync.model.repoRoot
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class XrayConfigTest {
    private val address = "198.51.100.9"
    private fun config(type: LinkType, link: String, at: String = address) =
        Json.parseToJsonElement(XrayConfig.config(TypedProfile(type, link), at)).jsonObject
    private fun out(type: LinkType, link: String) = config(type, link)["outbounds"]!!.jsonArray.single().jsonObject
    private fun JsonElement.at(path: String): String? =
        path.split('.').fold(this as JsonElement?) { e, k -> if (e is JsonArray) e.getOrNull(k.toInt()) else (e as? JsonObject)?.get(k) }
            ?.jsonPrimitive?.content

    /** The files the Go core's tests take too: a link, the address its name led to, and the settings it becomes. */
    @Test fun goldenFilesAgree() {
        val links = File(repoRoot, "androidtunnel/testdata/xray").listFiles { f -> f.extension == "link" }.orEmpty().sorted()
        assertEquals(listOf("hysteria2-hopping", "hysteria2-obfs", "hysteria2", "reality", "shadowsocks").sorted(), links.map { it.nameWithoutExtension }.sorted())
        for (f in links) {
            val text = f.readText()
            val at = File(f.path.removeSuffix(".link") + ".address").readText().trim()
            val type = assertNotNull(ShareLink.parse(text), f.name).type
            assertEquals(File(f.path.removeSuffix(".link") + ".json").readText(), XrayConfig.config(TypedProfile(type, text), at) + "\n", f.name)
        }
    }

    @Test fun realityAsTheServerWritesIt() {
        val o = out(LinkType.Reality, realityLink("home.example.org"))
        assertEquals("vless", o.at("protocol"))
        assertEquals(address, o.at("settings.address"))
        assertEquals("443", o.at("settings.port"))
        assertEquals(DEVICE_ID, o.at("settings.id"))
        assertEquals("xtls-rprx-vision", o.at("settings.flow"))
        assertEquals("reality", o.at("streamSettings.security"))
        assertEquals("www.microsoft.com", o.at("streamSettings.realitySettings.serverName"))
        assertEquals(SERVER_PUBLIC, o.at("streamSettings.realitySettings.publicKey"))
        assertEquals(SHORT, o.at("streamSettings.realitySettings.shortId"))
        assertEquals("chrome", o.at("streamSettings.realitySettings.fingerprint"))
        // the name of the server itself is nowhere: Xray looks nothing up
        assertTrue("home.example.org" !in o.toString())
    }

    @Test fun hysteria2WithItsPin() {
        val o = out(LinkType.Hysteria2, hysteriaLink())
        assertEquals("hysteria", o.at("protocol"))
        assertEquals(address, o.at("settings.address"))
        assertEquals("h3", o.at("streamSettings.tlsSettings.alpn.0"))
        assertEquals(PIN, o.at("streamSettings.tlsSettings.pinnedPeerCertSha256"))
        assertEquals("www.bing.com", o.at("streamSettings.tlsSettings.serverName"))
        assertEquals("Zm9vYmFy_-pass", o.at("streamSettings.hysteriaSettings.auth"))
        assertEquals("salamander", o.at("streamSettings.finalmask.udp.0.type"))
        assertNull(o.at("streamSettings.finalmask.udp.1.type"))
        assertTrue("allowInsecure" !in o.toString())
    }

    @Test fun hysteria2WithoutAPinIsRefused() {
        assertFailsWith<IllegalArgumentException> { XrayConfig.config(TypedProfile(LinkType.Hysteria2, hysteriaLink(pin = "")), address) }
    }

    @Test fun portHopping() {
        val o = out(LinkType.Hysteria2, hysteriaLink(hop = "20000-20199"))
        assertEquals("udphop", o.at("streamSettings.finalmask.udp.1.type"))
        assertEquals("20000-20199", o.at("streamSettings.finalmask.udp.1.settings.remotePorts"))
        assertEquals("intervalLocal,intervalRemote", o.at("streamSettings.finalmask.udp.1.settings.mode"))
        assertEquals("8444", o.at("settings.port"))
    }

    @Test fun shadowsocksWithTwoKeys() {
        val o = out(LinkType.Shadowsocks, shadowsocksLink())
        assertEquals("2022-blake3-aes-128-gcm", o.at("settings.method"))
        assertEquals("$SERVER_KEY:$USER_KEY", o.at("settings.password"))
    }

    @Test fun onlyWhatIsLinkedIsTaken() {
        fun fails(type: LinkType, link: String, at: String = address) {
            val e = assertFailsWith<IllegalArgumentException> { XrayConfig.config(TypedProfile(type, link), at) }
            // nothing of the profile is in what is thrown
            for (secret in listOf(DEVICE_ID, SERVER_PUBLIC, USER_KEY)) assertTrue(secret !in e.toString())
        }
        fails(LinkType.Hysteria2, realityLink())
        fails(LinkType.Reality, "vless://x")
        for (at in listOf("home.example.org", "", "127.1", "[2001:db8::1]")) fails(LinkType.Reality, realityLink(), at)
        assertEquals("2001:db8::1", config(LinkType.Reality, realityLink(), "2001:db8::1")["outbounds"]!!.jsonArray[0].at("settings.address"))
    }

    /** One way in, one way out, and no key that isn't listed here: nothing listens, reads a file or looks a name up. */
    @Test fun nothingButTheTunnelAndTheServer() {
        val allowed = setOf("log", "loglevel", "access", "stats", "policy", "system", "statsInboundUplink", "statsInboundDownlink", "inbounds",
            "tag", "protocol", "settings", "name", "mtu", "outbounds", "address", "port", "id", "encryption", "flow", "version", "method", "password",
            "streamSettings", "network", "security", "realitySettings", "serverName", "fingerprint", "publicKey", "shortId", "tlsSettings", "alpn",
            "pinnedPeerCertSha256", "hysteriaSettings", "auth", "finalmask", "udp", "type", "mode", "remotePorts", "interval")
        fun walk(e: JsonElement) {
            when (e) {
                is JsonObject -> e.forEach { (k, v) -> assertTrue(k in allowed, k); walk(v) }
                is JsonArray -> e.forEach(::walk)
                else -> {}
            }
        }
        for ((type, link) in listOf(LinkType.Reality to realityLink(), LinkType.Hysteria2 to hysteriaLink(),
            LinkType.Hysteria2 to hysteriaLink(hop = "20000-20199"), LinkType.Shadowsocks to shadowsocksLink())) {
            val c = config(type, link)
            walk(c)
            assertEquals(listOf("log", "stats", "policy", "inbounds", "outbounds"), c.keys.toList())
            val into = c["inbounds"]!!.jsonArray.single().jsonObject
            assertEquals(listOf("tun", "tun", "tun0", "1500"), listOf("tag", "protocol", "settings.name", "settings.mtu").map { into.at(it) })
            assertEquals("proxy", c["outbounds"]!!.jsonArray.single().at("tag"))
        }
    }
}
