package local.vpnsync.tv

import java.net.InetAddress
import java.net.Socket
import java.util.Base64
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import local.vpnsync.link.LinkType
import local.vpnsync.link.STANDARD
import local.vpnsync.link.STRONGER
import local.vpnsync.link.awgProfile
import local.vpnsync.model.BackupSeal
import local.vpnsync.link.hysteriaLink
import local.vpnsync.link.ovpnProfile
import local.vpnsync.link.realityLink
import local.vpnsync.link.shadowsocksLink

internal const val KEY = "aGVsbG8gdGhpcyBpcyBhIGtleSBvZiAzMiBieXRlcyE="
internal const val CONF = "[Interface]\nPrivateKey = $KEY\nAddress = 10.7.0.9/24\nDNS = 1.1.1.1\n\n[Peer]\nPublicKey = $KEY\nPresharedKey = $KEY\nEndpoint = 203.0.113.7:443\nAllowedIPs = 0.0.0.0/0, ::/0\nPersistentKeepalive = 25\n"

/** The code, the seal and the two ends of a hand-over to a TV (docs/tv-app.md), over this computer's own network. */
class TvHandOverTest {
    private val home = InetAddress.getByName("127.0.0.1")
    private val code = "7K2M9QXA4TBE"
    private val profile = TvProfile("Tokyo", "living-room-tv", CONF)

    @Test fun codes() {
        val many = List(300) { TvCode.make() }
        assertEquals(300, many.toSet().size)
        assertTrue(many.all { it.length == 12 && TvCode.read(it) == it && it.none { c -> c in "ILOU" } })
        assertEquals("7K2M-9QXA-4TBE", TvCode.shown(code))
        for (t in listOf("7k2m-9qxa-4tbe", " 7K2M 9QXA 4TBE ", "7K2M9QXA4TBE")) assertEquals(code, TvCode.read(t))
        assertEquals("0011AAAAAAAA", TvCode.read("oOiL-AAAA-AAAA"))
        for (t in listOf("", "7K2M-9QXA-4TB", "7K2M-9QXA-4TBE1", "7K2M-9QXA-4TB!", "7K2M-9QXA-4TBU")) assertNull(TvCode.read(t), t)
    }

    @Test fun addresses() {
        val a = TvAddress("192.168.1.20", 47800, code)
        assertEquals("vpnsync://tv?at=192.168.1.20:47800&code=7K2M9QXA4TBE", a.link)
        assertEquals(a, TvAddress.parse(a.link))
        assertEquals(a, TvAddress.of(" 192.168.1.20 ", "7k2m-9qxa-4tbe"))
        // (only a home network's: a link from somewhere can't have a profile sent across the internet)
        for (h in listOf("203.0.113.7", "8.8.8.8:47800", "192.168.1.300", "192.168.1.20:0", "192.168.1.20:70000", "tv.local", "192.168.1.20:47800/x", "::1", "")) assertNull(TvAddress.of(h, code), h)
        for (l in listOf("https://tv?at=192.168.1.20&code=$code", "vpnsync://other?at=192.168.1.20&code=$code", "vpnsync://tv?at=192.168.1.20", "vpnsync://tv", "x y")) assertNull(TvAddress.parse(l), l)
    }

    @Test fun theSeal() {
        val m = TvSeal.seal(profile, code)
        assertEquals(profile, TvSeal.open(m, code))
        assertNotEquals(m.toList(), TvSeal.seal(profile, code).toList())
        assertTrue("PrivateKey" !in m.decodeToString() && "Tokyo" !in m.decodeToString())
        assertFailsWith<BackupSeal.Failure.WrongPassphrase> { TvSeal.open(m, "7K2M9QXA4TBF") }
        for (i in listOf(20, m.size / 2, m.size - 1)) assertFailsWith<BackupSeal.Failure> { TvSeal.open(m.copyOf().also { it[i] = (it[i] + 1).toByte() }, code) }
        assertFailsWith<BackupSeal.Failure> { TvSeal.open(m.copyOf(40), code) }
        // an answer is to one message, and neither is taken for the other or for a backup
        val r = TvSeal.reply(m, "ok", code)
        assertEquals("ok", TvSeal.answer(r, m, code))
        assertNull(TvSeal.answer(r, TvSeal.seal(profile, code), code)); assertNull(TvSeal.answer(r, m, "7K2M9QXA4TBF")); assertNull(TvSeal.answer(m, m, code))
        assertFailsWith<BackupSeal.Failure.NotABackup> { TvSeal.open(r, code) }
        assertFailsWith<BackupSeal.Failure.NotABackup> { BackupSeal.open(m, code) }
    }

    /** One made with Python and openssl, as the vpn-sync command makes them. */
    @Test fun theCommandsMessage() {
        assertEquals(TvProfile("Tokyo", "tv", "[Interface]\n"), TvSeal.open(Base64.getDecoder().decode("VlBOU1lOQy1UViAxCgABAgMEBQYHCAkKCwwNDg9TYWx0ZWRfXx3LyGL2uY+4olSluZq9ucK9WChMMqTGRyWD9fOdxHQHCFgy5gA3rxKEGSEZWOXU/seS/Jvztv6ixRMrMUgS8F6BlJUEq6M/e/kCzeqozPUOY080fiibZqBY2hLUZcvE8Ob0AHs="), code))
    }

    @Test fun profiles() {
        assertNull(WireGuardConf.problem(CONF)); assertNull(WireGuardConf.problem(CONF.replace("\n", "\r\n"))); assertNull(WireGuardConf.problem("# phone\n" + CONF.lowercase().replace(KEY.lowercase(), KEY)))
        assertEquals("203.0.113.7:443", WireGuardConf.endpoint(CONF))
        fun p(c: String) = WireGuardConf.problem(c)
        assertEquals(WireGuardConf.Problem.NotAProfile, p("")); assertEquals(WireGuardConf.Problem.NotAProfile, p("client\nremote 203.0.113.7 1194\n")); assertEquals(WireGuardConf.Problem.NotAProfile, p("vless://x"))
        assertEquals(WireGuardConf.Problem.NotAProfile, p(CONF.substringBefore("[Peer]")))
        assertEquals(WireGuardConf.Problem.Disguised, p(CONF.replace("DNS =", "Jc = 4\nDNS =")))
        assertEquals(WireGuardConf.Problem.Programs, p(CONF.replace("DNS =", "PostUp = reboot\nDNS =")))
        for (l in listOf("PrivateKey", "Address", "PublicKey", "Endpoint", "AllowedIPs")) assertEquals(WireGuardConf.Problem.NotWhole, p(CONF.lines().filterNot { it.startsWith(l) }.joinToString("\n")), l)
        assertEquals(WireGuardConf.Problem.NotWhole, p(CONF.replace(KEY, "short")))
    }

    private class Tv(host: InetAddress, val keeps: Boolean = true, types: Set<LinkType> = setOf(LinkType.WireGuard)) {
        val got = LinkedBlockingQueue<TvProfile>(); val end = LinkedBlockingQueue<TvReceiver.End>()
        val r = TvReceiver(host, "7K2M9QXA4TBE", { got.add(it as TvProfile); if (keeps) TvReceiver.OK else TvReceiver.NOT_KEPT }, { end.add(it) }, types)
        val at = r.start()
    }

    @Test fun oneProfileAndNoMore() {
        val t = Tv(home)
        assertEquals(TvSender.Result.WrongCode, TvSender.send(t.at.copy(code = "AAAAAAAAAAAA"), profile))
        assertEquals(TvSender.Result.Disguised, TvSender.send(t.at, profile.copy(conf = CONF.replace("DNS =", "Jc = 4\nDNS ="))))
        assertEquals(TvSender.Result.NotTaken, TvSender.send(t.at, profile.copy(conf = "x")))
        assertTrue(t.got.isEmpty())
        assertEquals(TvSender.Result.Sent, TvSender.send(t.at, profile))
        assertEquals(profile, t.got.poll(5, TimeUnit.SECONDS)); assertEquals(TvReceiver.End.Taken, t.end.poll(5, TimeUnit.SECONDS))
        assertEquals(TvSender.Result.NoTV, TvSender.send(t.at, profile, connectMs = 1000))
    }

    private val both = setOf(LinkType.WireGuard, LinkType.AmneziaWG)

    @Test fun aDisguisedProfileIsTaken() {
        for (s in listOf(STANDARD, STRONGER)) {
            val t = Tv(home, types = both)
            val p = profile.copy(conf = awgProfile(s))
            assertEquals(TvSender.Result.Sent, TvSender.send(t.at, p, type = LinkType.AmneziaWG))
            assertEquals(p, t.got.poll(5, TimeUnit.SECONDS)); assertEquals(TvReceiver.End.Taken, t.end.poll(5, TimeUnit.SECONDS))
        }
    }

    @Test fun aTypeTheTvCannotUseIsRefused() {
        val t = Tv(home)
        val p = profile.copy(conf = awgProfile())
        // as a TV from before there were types answers: a sender that knows what it sent says the TV is too old
        assertEquals(TvSender.Result.Disguised, TvSender.send(t.at, p))
        assertEquals(TvSender.Result.TooOld, TvSender.send(t.at, p, type = LinkType.AmneziaWG))
        // (and the other answer an old one gives)
        assertEquals(TvSender.Result.TooOld, TvSender.send(t.at, profile.copy(conf = "vless://x"), type = LinkType.AmneziaWG))
        assertTrue(t.got.isEmpty())
        assertEquals(TvSender.Result.Sent, TvSender.send(t.at, profile))
    }

    @Test fun aHostileProfileIsRefused() {
        val t = Tv(home, types = both)
        fun peer(line: String) = CONF + line + "\n"
        fun own(line: String) = CONF.replace("DNS =", "$line\nDNS =")
        for (c in listOf(
            own("IncludedApplications = com.example.one"), own("ExcludedApplications = com.example.bank"), peer("IncludedApplications = a.b"),
            own("Table = off"), own("ListenPort = 1"), peer("Jc = 4"), peer("[Other]"), own("PostUp = reboot"), own("I1 = <b 0x00>"),
            awgProfile(STANDARD + "IncludedApplications = a.b\n"), awgProfile("Jc = 100000\n"), awgProfile(STANDARD + "I1 = <b 0x00>\n"),
            awgProfile(STANDARD + "PostUp = reboot\n"), "client\nremote 203.0.113.7 1194\n", "vless://id@203.0.113.7:443", "", "[Interface]\n",
        )) assertEquals(TvSender.Result.NotTaken, TvSender.send(t.at, profile.copy(conf = c)), c)
        assertTrue(t.got.isEmpty()); assertTrue(t.end.isEmpty())
        t.r.close()
    }

    @Test fun oneThatCouldntBeKeptMayComeAgain() {
        val t = Tv(home, keeps = false)
        repeat(2) { assertEquals(TvSender.Result.NotTaken, TvSender.send(t.at, profile)) }
        assertEquals(2, t.got.size); assertTrue(t.end.isEmpty()); t.r.close()
    }

    @Test fun tenWrongTries() {
        val t = Tv(home)
        repeat(TvReceiver.TRIES) { assertEquals(TvSender.Result.WrongCode, TvSender.send(t.at.copy(code = "AAAAAAAAAAAA"), profile)) }
        assertEquals(TvReceiver.End.TooManyTries, t.end.poll(5, TimeUnit.SECONDS))
        assertEquals(TvSender.Result.NoTV, TvSender.send(t.at, profile, connectMs = 1000)); assertTrue(t.got.isEmpty())
    }

    private fun raw(at: TvAddress, text: String): String = Socket(at.host, at.port).use { s ->
        s.soTimeout = 15_000; s.getOutputStream().write(text.encodeToByteArray()); s.shutdownOutput(); s.getInputStream().readBytes().decodeToString().substringBefore("\r\n")
    }

    /** What isn't a sender: a browser, a scanner, somebody who sends too much or nothing. None ends it, or counts as a try. */
    @Test fun others() {
        val t = Tv(home)
        assertEquals("HTTP/1.1 404 Not Found", raw(t.at, "GET / HTTP/1.1\r\nHost: x\r\n\r\n"))
        assertEquals("HTTP/1.1 404 Not Found", raw(t.at, "GET /vpnsync-tv HTTP/1.1\r\n\r\n"))
        assertEquals("HTTP/1.1 411 Length Required", raw(t.at, "POST /vpnsync-tv HTTP/1.1\r\n\r\n"))
        assertEquals("HTTP/1.1 413 Content Too Large", raw(t.at, "POST /vpnsync-tv HTTP/1.1\r\nContent-Length: 999999999\r\n\r\n"))
        assertEquals("HTTP/1.1 411 Length Required", raw(t.at, "POST /vpnsync-tv HTTP/1.1\r\nContent-Length: -5\r\n\r\n"))
        assertEquals("HTTP/1.1 403 Forbidden", raw(t.at, "POST /vpnsync-tv HTTP/1.1\r\nContent-Length: 5\r\n\r\nhello"))
        assertEquals("", raw(t.at, "POST /vpnsync-tv HTTP/1.1\r\nContent-Length: 500\r\n\r\nhello"))
        assertEquals("HTTP/1.1 400 Bad Request", raw(t.at, "hello\r\n\r\n")); assertEquals("HTTP/1.1 400 Bad Request", raw(t.at, ""))
        repeat(20) { raw(t.at, "GET / HTTP/1.0\r\n\r\n") }
        assertEquals(TvSender.Result.Sent, TvSender.send(t.at, profile))
    }

    @Test fun aClosedOneTakesNothing() {
        val t = Tv(home); t.r.close()
        assertEquals(TvSender.Result.NoTV, TvSender.send(t.at, profile, connectMs = 1000)); assertNull(t.end.poll(300, TimeUnit.MILLISECONDS))
    }

    private val linked = listOf(
        LinkType.Reality to realityLink(), LinkType.Hysteria2 to hysteriaLink(hop = "20000-20199"), LinkType.Shadowsocks to shadowsocksLink(),
        LinkType.OpenVPN to ovpnProfile("remote 203.0.113.9 1194\n# vpn-sync: second port\nremote 203.0.113.9 443 tcp\nserver-poll-timeout 10\n"),
    )

    @Test fun aLinkIsTakenByATvThatCanUseIt() {
        for ((type, link) in linked) {
            val t = Tv(home, types = setOf(LinkType.WireGuard, type))
            val p = profile.copy(conf = "$link\n")
            assertEquals(TvSender.Result.Sent, TvSender.send(t.at, p, type = type))
            assertEquals(p, t.got.poll(5, TimeUnit.SECONDS)); assertEquals(TvReceiver.End.Taken, t.end.poll(5, TimeUnit.SECONDS))
        }
    }

    @Test fun aLinkIsRefusedByATvThatCannotUseIt() {
        for ((type, link) in linked) {
            // every other type, but not this one
            val t = Tv(home, types = LinkType.entries.toSet() - type)
            val p = profile.copy(conf = link)
            assertEquals(TvSender.Result.TooOld, TvSender.send(t.at, p, type = type))
            assertTrue(t.got.isEmpty()); assertTrue(t.end.isEmpty())
            t.r.close()
        }
    }

    @Test fun aHostileLinkIsRefused() {
        val t = Tv(home, types = LinkType.entries.toSet())
        for (c in listOf(
            realityLink("192.168.1.1"), hysteriaLink("127.0.0.1"), shadowsocksLink("[fe80::1]"), realityLink("router.localhost"),
            hysteriaLink(pin = ""), realityLink().replace("#phone", "&x=1#phone"), realityLink().replace("type=tcp", "type=xhttp"),
            ovpnProfile("remote 192.168.1.1 1194\n"), ovpnProfile("remote 203.0.113.9 1194\nremote 10.0.0.1 443 tcp\nserver-poll-timeout 10\n"), ovpnProfile() + "up /bin/sh\n",
            ovpnProfile() + "http-proxy 203.0.113.1 3128\n", ovpnProfile() + "# OVPN_ACCESS_SERVER_AUTOLOGIN=1\n", ovpnProfile().dropLast(40),
            realityLink() + "\n" + realityLink(), "ss://x@203.0.113.7:8388", "tuic://a@203.0.113.7:443",
        )) assertEquals(TvSender.Result.NotTaken, TvSender.send(t.at, profile.copy(conf = c)), c)
        assertTrue(t.got.isEmpty()); assertTrue(t.end.isEmpty())
        t.r.close()
    }
}
