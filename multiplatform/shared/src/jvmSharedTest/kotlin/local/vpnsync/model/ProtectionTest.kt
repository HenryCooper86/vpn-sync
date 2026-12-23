package local.vpnsync.model

import java.net.Proxy
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.model.Protection.Resolver
import local.vpnsync.model.Protection.Resolver.Side
import local.vpnsync.model.Protection.Seen
import local.vpnsync.model.Protection.Way
import local.vpnsync.probe.DeviceNet
import local.vpnsync.probe.ProtectionCheck
import local.vpnsync.probe.Route
import local.vpnsync.probe.SystemProxy

/** "Am I Protected?": the cases of tests/test_shared.swift, and the asking with a made-up device. */
class ProtectionTest {
    private fun <T> english(block: () -> T): T {
        val was = Strings.language
        Strings.language = Strings.Language.English
        return try { block() } finally { Strings.language = was }
    }

    private val own = mapOf("Tokyo" to setOf("198.51.100.24", "2001:DB8:0::7"), "Oregon" to setOf("203.0.113.5"))
    private val within = listOf(Resolver("10.7.0.1", Side.inside))
    private val router = within + Resolver("192.168.1.1", Side.outside)

    private fun said(s: Seen): String {
        val p = Protection(s, own)
        val marks = p.rows.map { when (it.level) { Protection.Level.good -> "+"; Protection.Level.bad -> "-"; else -> "?" } }
        return (listOf(p.headline) + marks + (p.server ?: "none")).joinToString(" ")
    }

    @Test fun theAnswers() = english {
        assertEquals("You're protected + + + Tokyo", said(Seen("198.51.100.24", "2001:db8::7", Way.tunnel, resolvers = within)))
        assertEquals("You're protected + + + Oregon", said(Seen("203.0.113.5", way = Way.tunnel, resolvers = within)))
        assertEquals("Almost: site names are leaking + - + Tokyo", said(Seen("198.51.100.24", way = Way.tunnel, resolvers = router)))
        assertEquals("Almost: IPv6 goes around the VPN + + - Tokyo", said(Seen("198.51.100.24", "2001:db8:9::1", Way.tunnel, v6Outside = true, resolvers = within)))
        assertEquals("Almost: some programs go around the VPN + + - Tokyo", said(Seen("198.51.100.24", way = Way.proxy, resolvers = router)))
        assertEquals("You're protected + ? + Tokyo", said(Seen("198.51.100.24", way = Way.tunnel, resolvers = listOf(Resolver("127.0.0.1", Side.own)))))
        assertEquals("You're not protected - - - none", said(Seen("192.0.2.1", way = Way.open, resolvers = router)))
        assertEquals("You're not protected - + + none", said(Seen("192.0.2.1", way = Way.tunnel, resolvers = within)))
        assertEquals("You're not protected - + + none", said(Seen("192.0.2.1", "2001:db8::7", Way.tunnel, resolvers = within)))
        assertEquals("No VPN on this computer ? ? ? Tokyo", said(Seen("198.51.100.24", way = Way.open, resolvers = router)))
        val bare = Protection(Seen("198.51.100.24", way = Way.open, resolvers = router), own)
        assertEquals(listOf(Protection.Answer.almost, false, null, 0), listOf(bare.answer, bare.through, bare.past, bare.fix(Protection.Key.names).size))
        val split = Seen("198.51.100.24", way = Way.tunnel, resolvers = within, split = true)
        assertEquals("You're protected + + ? Tokyo", said(split))
        assertEquals("Your traffic goes through Tokyo, except to sites the VPN's profile sends directly.", Protection(split, own).summary)
        assertEquals("A proxy is on, but the internet doesn't see one of your servers.", Protection(Seen("192.0.2.1", way = Way.proxy, resolvers = router), own).summary)
        assertEquals("Nobody answered ? - ? none", said(Seen(way = Way.open, resolvers = router)))
    }

    @Test fun whatHelpsOnlyForWhatLeaks() = english {
        val leak = Protection(Seen("198.51.100.24", way = Way.tunnel, resolvers = router), own)
        assertEquals(listOf(0, 3, 0), Protection.Key.entries.map { leak.fix(it).size })
        assertEquals("Still so? In your computer's network settings, open the connection you use.", leak.fix(Protection.Key.names)[1])
        assertEquals("Site names go straight from this computer to 192.168.1.1", leak.past)
        assertEquals("This computer asks 192.168.1.1 for them, outside the VPN.", leak.row(Protection.Key.names).text)

        val six = Seen("198.51.100.24", "2001:db8:9::1", Way.tunnel, v6Outside = true, resolvers = within)
        val desktop = Protection(six, own).fix(Protection.Key.around)
        assertEquals(3, desktop.size)
        assertEquals("There, turn IPv6 off for this connection.", desktop.last())
        val phone = Protection(six, own, android = true)
        assertEquals("Or use mobile data or another Wi-Fi: this one gives IPv6 addresses.", phone.fix(Protection.Key.around).last())
        assertEquals("This phone", phone.deviceTitle)
        assertEquals("Everything from this phone goes through Tokyo.", Protection(Seen("198.51.100.24", way = Way.tunnel, resolvers = within), own, android = true).summary)
    }

    @Test fun aServicesAnswer() {
        assertEquals(
            listOf("192.0.2.9", "192.0.2.9", null, null, "2001:db8::1", null, null, null),
            listOf(
                ProtectionCheck.address("fl=1\nip=192.0.2.9\nts=2\n", false), ProtectionCheck.address("192.0.2.9\n", false),
                ProtectionCheck.address("<html>\n192.0.2.9", false), ProtectionCheck.address("192.0.2.9", true),
                ProtectionCheck.address("ip=2001:db8::1", true), ProtectionCheck.address("2001:db8::1", false),
                ProtectionCheck.address("::ffff:192.0.2.9", true), ProtectionCheck.address("localhost", false),
            ),
        )
        assertEquals(Protection.plain("[2001:DB8:0::7]"), Protection.plain("2001:db8::7"))
        val request = ProtectionCheck.request(ProtectionCheck.four[1])
        assertEquals("Mozilla/5.0", request.header("User-Agent"))
        assertNull(request.header("Cookie"))
    }

    @Test fun loopbackIsThisDevicesOwn() {
        assertEquals(Side.own, Route.side("127.0.0.1") { false })
        assertNull(Route.side("not an address at all") { false })
    }

    @Test fun theFirstAnswerCounts() = runBlocking {
        assertEquals("b", ProtectionCheck.first(listOf("slow", "b")) { if (it == "slow") awaitCancellation() else it })
        assertEquals("b", ProtectionCheck.first(listOf("broken", "b")) { if (it == "broken") error("odd") else it })
        assertNull(ProtectionCheck.first(listOf("x", "y")) { null })
    }

    private class Net(val tunnel: Boolean, val proxied: SystemProxy? = null, val six: Side? = Side.inside, val broken: Boolean = false) : DeviceNet {
        override fun side(address: String) = six
        override fun tunnelOn() = if (broken) error("odd system") else tunnel
        override fun proxy() = if (broken) error("odd system") else proxied
        override fun resolvers() = if (broken) throw UnsupportedOperationException() else listOf(Resolver("10.7.0.1", Side.inside))
    }

    @Test fun looking() = runBlocking {
        val asked = mutableListOf<Pair<String, Boolean>>()
        val answer: suspend (String, Boolean, Proxy?) -> String? = { url, v6, _ ->
            synchronized(asked) { asked += url to v6 }
            if (v6) "2001:db8::7" else "198.51.100.24"
        }
        val tunnel = ProtectionCheck.look(Net(tunnel = true, proxied = SystemProxy()), answer)
        assertEquals(Seen("198.51.100.24", "2001:db8::7", Way.tunnel, resolvers = within), tunnel)
        assertEquals(true, asked.all { (url, v6) -> url in (if (v6) ProtectionCheck.six else ProtectionCheck.four) })
        assertEquals(Way.proxy, ProtectionCheck.look(Net(tunnel = false, proxied = SystemProxy()), answer).way)
        assertEquals(true, ProtectionCheck.look(Net(tunnel = true, six = Side.outside), answer).v6Outside)
        // (a way that can't be told is no leak)
        assertEquals(false, ProtectionCheck.look(Net(tunnel = true, six = null), answer).v6Outside)
        assertEquals(Seen("198.51.100.24", "2001:db8::7", Way.open), ProtectionCheck.look(Net(tunnel = true, broken = true), answer))
    }
}
