@file:OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
package local.vpnsync.link

import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runTest
import local.vpnsync.Strings
import local.vpnsync.platform.MemoryPrefs
import local.vpnsync.platform.MemorySecrets

/** Connect away from Wi-Fi you trust: the decision, and that it acts once on each network. */
class AwayTest {
    @AfterTest fun reset() { Strings.language = Strings.Language.System }

    private val trusted = listOf("home")
    private fun decide(net: Net, keptOn: Boolean = false, other: Boolean = false) = awayDecision(net, trusted, keptOn, other)

    @Test fun theDecision() {
        assertEquals(AwayDo.Disconnect, decide(Net.Wifi("home")))
        assertEquals(AwayDo.Connect, decide(Net.Wifi("cafe")))
        assertEquals(AwayDo.Connect, decide(Net.Wifi(null)))                    // (a name that isn't known isn't trusted)
        assertEquals(AwayDo.Connect, decide(Net.Wifi("Home")))
        assertEquals(AwayDo.Connect, decide(Net.Other))
        assertEquals(AwayDo.Nothing, decide(Net.None))
        assertEquals(AwayDo.Nothing, decide(Net.Wifi("home"), keptOn = true))   // (Android's Always-on keeps it)
        assertEquals(AwayDo.Nothing, decide(Net.Wifi("cafe"), other = true))    // (another VPN app isn't pushed out)
        assertEquals(AwayDo.Disconnect, decide(Net.Wifi("home"), other = true))
    }

    private class Fx(val scope: TestScope, val prefs: MemoryPrefs = MemoryPrefs(), keepsShut: Boolean = false) {
        init { Strings.language = Strings.Language.English }
        val now = { scope.testScheduler.currentTime + 1_800_000_000_000L }
        val engine = FakeEngine(now).also { it.keepsShut = keepsShut }; val typed = TypedEngine(engine)
        val secrets = MemorySecrets().apply { set("this.Lab", profile(TOKYO)) }
        val t = run { prefs.setString("this.profiles", "[\"Lab/phone\"]"); ThisDevice(prefs, secrets, typed, scope.backgroundScope, now) }
        var other = false
        var may = true
        val away = Away(prefs, { t }, allowed = { may }) { other }
        /** What the app does: it looks again when the connection is there or gone. */
        fun later() { scope.advanceTimeBy(1_100); away.look(); scope.advanceTimeBy(1_100) }
    }

    @Test fun offItDoesNothing() = runTest {
        val f = Fx(this)
        f.away.seen(Net.Other); f.later()
        assertEquals(LinkState.Off, f.t.link); assertNull(f.away.notice())
    }

    @Test fun itConnectsAwayAndDisconnectsWhereItIsTrusted() = runTest {
        val f = Fx(this)
        f.away.enable(true); f.away.seen(Net.Wifi("home")); f.later()
        assertEquals(LinkState.Connected, f.t.link)                             // (nothing is trusted yet)
        f.away.trust("home"); f.later()
        assertEquals(LinkState.Off, f.t.link); assertNull(f.engine.up)
        assertEquals("On a Wi-Fi you trust.", f.away.notice()?.text)
        f.away.seen(Net.None); f.later(); f.away.seen(Net.Other); f.later()
        assertEquals(LinkState.Connected, f.t.link)
        f.away.seen(Net.Wifi("home")); f.later()
        assertEquals(LinkState.Off, f.t.link)
        f.away.seen(Net.Wifi("cafe")); f.later()
        assertEquals(LinkState.Connected, f.t.link)
        f.away.forget("home")
        f.t.disconnect(); runCurrentAll(f)
    }

    /** A trusted Wi-Fi is one of the ways out of a connection that is over and lets nothing out: the person said that there's to be no VPN there. */
    @Test fun aTrustedWifiEndsOneThatLetsNothingOut() = runTest {
        val f = Fx(this); f.engine.keepsShut = true
        val broken = LinkFailed(LinkFailed.Why.Other, sentence = "Broken off.")
        f.away.enable(true); f.away.trust("home"); f.away.seen(Net.Other); f.later(); assertEquals(LinkState.Connected, f.t.link)
        f.engine.over = broken; f.later(); assertEquals(LinkState.NoAnswer, f.t.link); assertEquals("true", f.prefs.values["this.reached"])
        // no network, and another that isn't trusted: it stays so
        for (net in listOf(Net.None, Net.Other, Net.Wifi("cafe"), Net.Wifi(null))) { f.away.seen(net); f.later(); assertEquals(LinkState.NoAnswer, f.t.link); assertEquals(0, f.engine.opened) }
        f.away.seen(Net.Wifi("home")); f.later()
        assertEquals(LinkState.Off, f.t.link); assertNull(f.engine.up); assertEquals(1, f.engine.opened); assertNull(f.prefs.values["this.reached"]); assertNull(f.t.note)
        // away again: a first connection, which is off when it fails for good
        f.engine.answers = false; f.away.seen(Net.Other); f.scope.advanceTimeBy(1_100); assertEquals(LinkState.Connecting, f.t.link); assertEquals(false, f.engine.options!!.hold)
        f.typed.ended = broken; f.later(); assertEquals(LinkState.Off, f.t.link); assertEquals("Broken off.", f.t.detail); assertNull(f.engine.up)
        // the same while it's being tried again from there
        f.engine.answers = true; f.away.seen(Net.Wifi("cafe")); f.later(); f.engine.over = broken; f.later(); f.engine.dead = true; f.t.tryAgain(); f.scope.advanceTimeBy(1_100)
        f.away.seen(Net.Wifi("home")); f.scope.advanceTimeBy(60_000); f.away.look(); f.scope.advanceTimeBy(1_100)
        assertEquals(LinkState.Off, f.t.link); assertNull(f.engine.up)
    }

    /** But not while Android keeps the VPN on, which is known also right after the app was ended and is back. */
    @Test fun aTrustedWifiLeavesWhatAndroidKeepsOnAndLetsNothingOut() = runTest {
        for (keeps in listOf(true, false)) {
            val f = Fx(this, MemoryPrefs().apply { setBool("this.on", true); setString("this.reached", "true"); setString("this.types", """{"Lab/phone":{"use":"openvpn","has":["openvpn"]}}""") }, keepsShut = true)
            f.secrets.set("this/openvpn/Lab", ovpnProfile("remote $TOKYO 1194\n")); f.engine.keptOn = keeps; f.engine.dead = true
            f.away.enable(true); f.away.trust("home"); f.t.connectAgain(started = false); f.away.seen(Net.Wifi("home"))
            repeat(60) { f.later() }
            assertEquals("shut", f.engine.log.first()); assertEquals(if (keeps) LinkState.NoAnswer else LinkState.Off, f.t.link); assertEquals(if (keeps) 0 else 1, f.engine.opened)
        }
    }

    @Test fun aPersonsPressStandsUntilTheNetworkIsAnother() = runTest {
        val f = Fx(this)
        f.away.enable(true); f.away.trust("home"); f.away.seen(Net.Wifi("cafe")); f.later()
        f.t.disconnect(); f.later(); f.away.seen(Net.Wifi("cafe")); f.later()
        assertEquals(LinkState.Off, f.t.link)
        f.away.seen(Net.Wifi("home")); f.later()
        f.t.connect(); f.later(); f.away.seen(Net.Wifi("home")); f.later()
        assertEquals(LinkState.Connected, f.t.link)
        f.away.seen(Net.Other); f.later()
        assertEquals(LinkState.Connected, f.t.link)
        f.t.disconnect(); runCurrentAll(f)
    }

    @Test fun whatAndroidKeepsOnStaysAndAnotherVpnIsLeftAlone() = runTest {
        val f = Fx(this)
        f.engine.keptOn = true
        f.away.enable(true); f.away.trust("home"); f.away.seen(Net.Other); f.later()
        f.away.seen(Net.Wifi("home")); f.later()
        assertEquals(LinkState.Connected, f.t.link)
        f.t.disconnect(); f.later()
        f.other = true; f.away.seen(Net.Wifi("cafe")); f.later()
        assertEquals(LinkState.Off, f.t.link)
    }

    @Test fun theListIsKeptAndStopUsingSwitchesItOff() = runTest {
        val f = Fx(this)
        f.away.enable(true); f.away.trust("My Home \"5G\""); f.away.trust("a"); f.away.trust("a")
        val again = Away(f.prefs, { f.t })
        assertEquals(true, again.enabled); assertEquals(listOf("My Home \"5G\"", "a"), again.names)
        f.t.whenStopped = { f.away.enable(false) }
        f.t.stopUsing(); runCurrentAll(f)
        assertEquals(false, f.away.enabled)
    }

    @Test fun aWifiWithoutInternetBesideAnotherNetworkDoesntCount() {
        val home = Under(wifi = true, validated = true, name = "home")
        val dead = Under(wifi = true, validated = false, name = "home")
        val mobile = Under(wifi = false, validated = true)
        assertEquals(Net.None, netUnder(emptyList()))
        assertEquals(Net.Wifi("home"), netUnder(listOf(home)))
        assertEquals(Net.Wifi("home"), netUnder(listOf(mobile, home)))
        assertEquals(Net.Other, netUnder(listOf(mobile)))
        assertEquals(Net.Other, netUnder(listOf(dead, mobile)))                 // (what goes out goes over mobile data)
        assertEquals(Net.Wifi("home"), netUnder(listOf(dead)))                  // (nothing else: it's where the phone is)
        assertEquals(Net.Wifi("cafe"), netUnder(listOf(dead, Under(wifi = true, validated = true, name = "cafe"))))
    }

    @Test fun onAgainItWaitsToHearWhichNetworkThisIs() = runTest {
        val f = Fx(this)
        f.away.enable(true); f.away.trust("home"); f.away.seen(Net.Wifi("home")); f.later()
        f.away.enable(false); f.t.connect(); f.later()
        f.away.enable(true); f.later()                                          // (in a cafe by now, or anywhere)
        assertEquals(Net.None, f.away.net)
        assertEquals(LinkState.Connected, f.t.link)
        f.away.seen(Net.Wifi("cafe")); f.later()
        assertEquals(LinkState.Connected, f.t.link)
        f.t.disconnect(); runCurrentAll(f)
    }

    @Test fun whenAndroidNoLongerLetsItBeAVpnItSaysSo() = runTest {
        val f = Fx(this)
        f.may = false; f.engine.may = false
        f.away.enable(true); f.away.seen(Net.Other); f.later()
        assertEquals(LinkState.Off, f.t.link)
        assertEquals("Android no longer lets VPN Sync be a VPN, so it doesn't connect by itself. Press Connect and say yes to Android's question.", f.away.warning())
        assertEquals(f.away.warning(), f.away.notice()?.text)
        // given back: it connects on the network there is
        f.may = true; f.engine.may = true; f.away.seen(Net.Other); f.later()
        assertEquals(LinkState.Connected, f.t.link); assertNull(f.away.warning())
        f.t.disconnect(); runCurrentAll(f)
    }

    @Test fun givenBackByConnectThePressStands() = runTest {
        val f = Fx(this)
        f.may = false; f.engine.may = false
        f.away.enable(true); f.away.trust("home"); f.away.seen(Net.Wifi("home")); f.later()
        f.may = true; f.engine.may = true; f.t.connect(); f.later(); f.later()
        assertEquals(LinkState.Connected, f.t.link)                             // (though this Wi-Fi is trusted)
        assertNull(f.away.warning())
        f.t.disconnect(); runCurrentAll(f)
    }

    private fun runCurrentAll(f: Fx) = f.scope.advanceTimeBy(1_100)
}
