package local.vpnsync.link

import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal const val DEVICE_ID = "0b8f6a4e-2f0c-4d52-9a57-6a1f3c2b9d10"
internal const val SERVER_PUBLIC = "c2FtcGxlLXB1YmxpYy1rZXktb2YtdGhlLXNlcnZlcjE"
internal const val SHORT = "0123456789abcdef"
internal const val PIN = "aabbccddeeff00112233445566778899aabbccddeeff00112233445566778899"
/** "server-key-00001" and "user-key-0000001" in base 64. */
internal const val SERVER_KEY = "c2VydmVyLWtleS0wMDAwMQ=="
internal const val USER_KEY = "dXNlci1rZXktMDAwMDAwMQ=="

/** As server/bin/vpn-reality writes it. */
internal fun realityLink(host: String = "203.0.113.7", port: Int = 443, name: String = "phone") =
    "vless://$DEVICE_ID@$host:$port?encryption=none&flow=xtls-rprx-vision&security=reality&sni=www.microsoft.com&fp=chrome" +
        "&pbk=$SERVER_PUBLIC&sid=$SHORT&type=tcp&headerType=none#$name"

/** As server/addons/hysteria2.sh writes it. */
internal fun hysteriaLink(host: String = "203.0.113.7", hop: String = "", pin: String = "&pinSHA256=$PIN", password: String = "Zm9vYmFy_-pass") =
    "hysteria2://$password@$host:8444/?obfs=salamander&obfs-password=00112233445566778899aabb&sni=www.bing.com" +
        (if (hop.isEmpty()) "" else "&mport=$hop") + "&insecure=1$pin#phone"

/** As server/addons/shadowsocks.sh writes it. */
internal fun shadowsocksLink(
    host: String = "203.0.113.7", plain: String = "2022-blake3-aes-128-gcm:$SERVER_KEY:$USER_KEY", name: String = "phone",
) = "ss://" + Base64.getUrlEncoder().withoutPadding().encodeToString(plain.toByteArray()) + "@$host:8388#$name"

class ShareLinkTest {
    private fun refused(vararg links: String) = links.forEach { assertNull(ShareLink.parse(it), it) }

    @Test fun realityAsTheServerWritesIt() {
        val l = ShareLink.parse(realityLink() + "\n") as ShareLink.Reality
        assertEquals(ShareLink.Reality("203.0.113.7", 443, DEVICE_ID, "www.microsoft.com", "chrome", SERVER_PUBLIC, SHORT), l)
        assertEquals(LinkType.Reality, l.type)
        assertEquals("203.0.113.7:443", l.endpoint)
        assertEquals("home.example.org", ShareLink.parse(realityLink("home.example.org"))?.host)
        // headerType says nothing
        assertNotNull(ShareLink.parse(realityLink().replace("&headerType=none", "")))
    }

    @Test fun xhttpIsRefused() {
        refused(
            "vless://$DEVICE_ID@203.0.113.7:8448?encryption=none&security=reality&sni=www.microsoft.com&fp=chrome&pbk=$SERVER_PUBLIC&sid=$SHORT&type=xhttp&path=%2F0011223344556677&mode=auto#phone",
            realityLink().replace("type=tcp", "type=xhttp"),
        )
    }

    @Test fun hysteria2WithItsPin() {
        val l = ShareLink.parse(hysteriaLink()) as ShareLink.Hysteria2
        assertEquals(ShareLink.Hysteria2("203.0.113.7", 8444, "Zm9vYmFy_-pass", "www.bing.com", PIN, "00112233445566778899aabb", null), l)
        // without the disguise of the packets
        val plain = ShareLink.parse(hysteriaLink().replace("obfs=salamander&obfs-password=00112233445566778899aabb&", "")) as ShareLink.Hysteria2
        assertNull(plain.obfsPassword)
    }

    @Test fun portHopping() {
        assertEquals("20000-20199", (ShareLink.parse(hysteriaLink(hop = "20000-20199")) as ShareLink.Hysteria2).hop)
        for (r in listOf("20000", "20000-20008", "20000-21000", "20199-20000", "1000-1100", "65000-65536", "20000-20199,30000", "a-b")) {
            refused(hysteriaLink(hop = r))
        }
    }

    @Test fun shadowsocksWithTwoKeys() {
        val l = ShareLink.parse(shadowsocksLink()) as ShareLink.Shadowsocks
        assertEquals(ShareLink.Shadowsocks("203.0.113.7", 8388, "2022-blake3-aes-128-gcm", "$SERVER_KEY:$USER_KEY"), l)
        refused(
            shadowsocksLink(plain = "2022-blake3-aes-128-gcm:$SERVER_KEY"),
            shadowsocksLink(plain = "aes-256-gcm:$SERVER_KEY:$USER_KEY"),
            shadowsocksLink(plain = "2022-blake3-aes-128-gcm:$SERVER_KEY:short"),
            shadowsocksLink(plain = "2022-blake3-aes-128-gcm:$SERVER_KEY:$USER_KEY:x"),
            // the older form, all of it in base 64
            "ss://" + Base64.getEncoder().encodeToString("2022-blake3-aes-128-gcm:$SERVER_KEY:$USER_KEY@203.0.113.7:8388".toByteArray()) + "#phone",
            // and SIP002's other way, in the open
            "ss://2022-blake3-aes-128-gcm:x@203.0.113.7:8388#phone",
        )
    }

    @Test fun anUnknownParameterIsRefused() {
        refused(
            realityLink().replace("&sid=", "&spx=%2F&sid="),
            realityLink().replace("#phone", "&allowInsecure=1#phone"),
            hysteriaLink().replace("&insecure=1", "&insecure=1&alpn=h3"),
            hysteriaLink().replace("&insecure=1", "&up=100"),
            shadowsocksLink().replace("#phone", "?plugin=obfs-local#phone"),
            shadowsocksLink().replace(":8388", ":8388/"),
        )
        // a value the server doesn't write
        refused(
            realityLink().replace("fp=chrome", "fp=unsafe"), realityLink().replace("security=reality", "security=none"),
            realityLink().replace("flow=xtls-rprx-vision", "flow="), realityLink().replace("encryption=none", "encryption=aes"),
            realityLink().replace("headerType=none", "headerType=http"), realityLink().replace("sni=www.microsoft.com", "sni=a_b"),
            hysteriaLink().replace("obfs=salamander", "obfs=other"), hysteriaLink().replace("insecure=1", "insecure=yes"),
            hysteriaLink(pin = "&pinSHA256=abcd"), hysteriaLink().replace("obfs=salamander&", ""),
        )
        // or one that is missing
        for (p in listOf("encryption", "flow", "security", "sni", "fp", "pbk", "sid", "type")) refused(realityLink().replace(Regex("([?&])$p=[^&#]*&?"), "$1"))
        refused(hysteriaLink().replace("&sni=www.bing.com", ""), hysteriaLink().replace(Regex("obfs-password=[0-9a-f]*&"), ""))
    }

    // (the core wouldn't take it, so it isn't kept to fail when connecting: core/xray_settings.go, hostName)
    @Test fun aSiteThatIsNoNameIsRefused() {
        for (site in listOf("-www.microsoft.com", ".microsoft.com", ".com")) refused(realityLink().replace("www.microsoft.com", site), hysteriaLink().replace("www.bing.com", site))
        assertNotNull(ShareLink.parse(realityLink().replace("www.microsoft.com", "x.co")))
    }

    @Test fun aRepeatedParameterIsRefused() {
        refused(
            realityLink().replace("#phone", "&sid=$SHORT#phone"),
            realityLink().replace("#phone", "&sni=example.com#phone"),
            hysteriaLink().replace("&insecure=1", "&insecure=1&pinSHA256=$PIN"),
            realityLink().replace("&sid=", "&&sid="), realityLink().replace("#phone", "&#phone"),
        )
    }

    @Test fun whatIsNotALinkIsRefused() {
        refused(
            "", "vless://", "hysteria2://", "ss://", "https://example.com", "VLESS://x", " " + realityLink(), realityLink() + " ",
            realityLink() + "\n" + realityLink(), realityLink().replace("vless://", "vmess://"), realityLink().replace("@", ""),
            realityLink().replace("@", "@@"), realityLink().replace(DEVICE_ID, "not-an-id"), hysteriaLink(password = "user:pass"),
            hysteriaLink(password = ""), realityLink(port = 0), realityLink(port = 65536), realityLink().replace(":443", ":0443"),
            realityLink().replace(":443", ""), realityLink(host = ""), realityLink(host = "-a.example"), realityLink(host = "a..example"),
            // other ways of writing an address, which the system would still read as one
            realityLink(host = "127.1"), realityLink(host = "2130706433"), realityLink(host = "0x7f.0.0.1"), realityLink(host = "localhost"),
            realityLink(host = "203.0.113.256"), hysteriaLink().replace(":8444/", ":8444/path"), realityLink().replace(":443?", ":443/?"),
        )
    }

    @Test fun anOverLongLinkIsRefused() {
        assertNotNull(ShareLink.parse(realityLink(name = "a".repeat(1700))))
        refused(realityLink(name = "a".repeat(2048)))
    }

    @Test fun controlCharactersAreRefused() {
        refused(
            realityLink(name = "a\u0000b"), realityLink(name = "a\tb"), realityLink(name = "a%0Ab"), realityLink(name = "a%00"),
            realityLink().replace("www.microsoft.com", "www.microsoft.com\u0007"), realityLink().replace("sni=www", "sni=%0awww"),
            hysteriaLink(password = "pa%0dss"), "\u0001" + realityLink(),
        )
    }

    @Test fun anIpv6ServerIsInBrackets() {
        val l = assertNotNull(ShareLink.parse(realityLink("[2001:db8::7]")))
        assertEquals("2001:db8::7", l.host)
        assertEquals("[2001:db8::7]:443", l.endpoint)
        refused(realityLink("2001:db8::7"), realityLink("[2001:db8::zz]"), realityLink("[203.0.113.7]"), realityLink("[fe80::1%25eth0]"),
            realityLink("[2001:db8::7"))
    }

    @Test fun percentEncodingAndNames() {
        // as urllib's quote writes a password and a name; a name in any script
        assertEquals("a/b+c=d@e:f", (ShareLink.parse(hysteriaLink(password = "a%2Fb%2Bc%3Dd%40e%3Af")) as ShareLink.Hysteria2).password)
        assertNotNull(ShareLink.parse(realityLink(name = "%E6%89%8B%E6%9C%BA")))
        assertNotNull(ShareLink.parse(realityLink(name = "手机")))
        assertNotNull(ShareLink.parse(shadowsocksLink(name = "Tokyo%20%C2%B7%20phone")))
        assertNotNull(ShareLink.parse(realityLink().substringBefore('#')))
        refused(realityLink(name = "%"), realityLink(name = "%2"), realityLink(name = "%zz"), realityLink(name = "%FF"), realityLink(name = "a#b"),
            hysteriaLink(password = "%C3"), realityLink().replace("www.microsoft.com", "手机.com"))
    }

    @Test fun nothingOfItIsPrinted() {
        for ((link, type) in listOf(realityLink() to "reality", hysteriaLink() to "hysteria2", shadowsocksLink() to "shadowsocks")) {
            val l = assertNotNull(ShareLink.parse(link))
            assertEquals("ShareLink($type)", l.toString())
            assertEquals("[ShareLink($type)]", listOf(l).toString())
        }
    }

    @Test fun whatIsOutOnTheInternet() {
        for (h in listOf("203.0.113.7", "8.8.8.8", "172.32.0.1", "100.63.0.1", "100.128.0.1", "192.0.1.1", "198.20.0.1", "home.example.org",
            "2001:db8::7", "64:ff9b::808:808", "2002:808:808::1")) assertTrue(ShareLink.isPublic(h), h)
        for (h in listOf("0.0.0.0", "10.0.0.1", "127.0.0.1", "169.254.1.1", "172.16.0.1", "172.31.255.255", "192.168.1.1", "224.0.0.1",
            "255.255.255.255", "::", "::1", "fe80::1", "fc00::1", "fd12::1", "ff02::1", "::ffff:192.168.1.1", "::ffff:127.0.0.1",
            "100.64.0.1", "100.127.255.255", "192.0.0.8", "198.18.0.1", "198.19.255.255", "64:ff9b::a00:1", "64:ff9b::c0a8:101", "2002:a00:1::1",
            "2002:7f00:1::", "a.localhost", "localhost.localdomain", "localhost", "127.1")) assertTrue(!ShareLink.isPublic(h), h)
    }
}
