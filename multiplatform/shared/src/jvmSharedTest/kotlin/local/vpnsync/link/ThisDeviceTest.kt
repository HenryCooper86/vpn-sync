@file:OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
package local.vpnsync.link

import kotlin.test.Test
import kotlin.test.assertFailsWith
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import local.vpnsync.model.SSHError
import local.vpnsync.model.StoreError
import local.vpnsync.model.check
import local.vpnsync.platform.Secrets
import local.vpnsync.store.FakeConnection
import local.vpnsync.store.Store
import local.vpnsync.store.StoreTest
import local.vpnsync.store.exported
import local.vpnsync.store.importExported
import local.vpnsync.store.ok
import local.vpnsync.store.relayOff
import local.vpnsync.store.remove
import local.vpnsync.model.TwoServers
import local.vpnsync.ui.AppStore
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.DeviceSheetModel
import local.vpnsync.ui.devices.LostDeviceModel

/**
 * This device on made-up servers that a VPN is in the way of, as with real ones: a connection made with the tunnel in one
 * state is dead in another, a tunnel whose keys the server doesn't know lets nothing through, and new keys that are asked for
 * through the tunnel they end never come to an answer.
 */
class ThisDeviceTest : StoreTest() {
    private class Server(val host: String) {
        /** Each device's keys, by how often they were made. */
        val devices = mutableMapOf("pixel" to 1, "tv" to 1)
        fun profile(d: String, endpoint: String = host): String = profile(endpoint, mark = "$d@$host #${devices[d]}")
    }
    private val tokyo = Server(TOKYO); private val paris = Server(PARIS)
    /** Two servers in a row: pixel comes in through Tokyo and out of Paris. */
    private var relayed = false
    /** Nothing gets to a server from here without the VPN. */
    private var walled = false
    private lateinit var engine: FakeEngine
    /** What was done on the servers, with what was up at that moment. */
    private val log = mutableListOf<String>()
    private val opened = mutableListOf<String?>()          // (what was up as each connection was made)
    private var fails: (String) -> Throwable? = { null }
    /** How long new keys take. */
    private val slow = 20_000L

    private fun works(conf: String?): Boolean = conf == null && !walled || conf != null && listOf(tokyo, paris).any { s ->
        s.devices.any { (d, n) -> "$d@${s.host} #$n" in conf } && (!relayed || s !== paris || "pixel" in tokyo.devices)
    }

    private fun tar(name: String, text: String): String {
        val h = CharArray(512) { '\u0000' }
        fun put(at: Int, s: String) = s.forEachIndexed { i, c -> h[at + i] = c }
        put(0, name); put(100, "0000600\u0000"); put(124, "%011o\u0000".format(text.length)); put(156, "0"); put(257, "ustar\u000000")
        put(148, "%06o\u0000 ".format(h.sumOf { it.code } + 8 * 32))
        return String(h) + text + "\u0000".repeat((512 - text.length % 512) % 512) + "\u0000".repeat(1024)
    }

    private fun servers() {
        connector.refuse = { if (works(engine.up)) { opened += engine.up; null } else SSHError.Timeout }
        connector.takes = { if ("vpn-rekey" in it) slow else 0L }
        connector.respondOn = answer@{ c: FakeConnection, command ->
            val s = if (c.host == TOKYO) tokyo else paris
            if (opened[connector.opened.indexOf(c)] != engine.up || !works(engine.up)) throw SSHError.Timeout
            val words = command.substringAfter("/usr/local/sbin/", "").replace("'", "").split(" ")
            fails(command)?.let { throw it }
            fun did(what: String) { log += "$what on ${if (s === tokyo) "Tokyo" else "Paris"}, ${if (engine.up == null) "VPN off" else "VPN on"}" }
            when (words[0]) {
                "vpn-export-profiles" -> if (words[1] == "--list") ok(s.devices.keys.joinToString("") { "DEVICE\t$it\t1\t1\t0\t1\n" })
                    else if (words[2] !in s.devices) ok("", 66, "no such device")
                    else { log += "fetched ${words[2]}"; ok(tar("WireGuard/${words[2]}.conf", s.profile(words[2], if (relayed && s === paris) TOKYO else s.host))) }
                "vpn-rekey" -> { did("new keys"); s.devices[words[1]] = s.devices[words[1]]!! + 1; if (!works(engine.up)) throw SSHError.Timeout; ok("REKEYED=${words[1]}\n") }
                "vpn-remove-client" -> { did("removed"); words.drop(1).forEach { s.devices.remove(it) }; if (!works(engine.up)) throw SSHError.Timeout; ok("") }
                "vpn-relay" -> when {
                    words[1] == "unvia" -> { did("let go"); paris.devices.remove("pixel"); relayed = false; ok("") }
                    words[1] == "status" && relayed && s === tokyo -> ok("RELAY\t51900\t$PARIS\t51820\tParis\n${if ("pixel" in tokyo.devices) "FIRST" else "LEFT"}\tpixel\tParis\n")
                    else -> ok("")
                }
                else -> null
            }
        }
    }

    private fun TestScope.device(secrets: Secrets = platform.secrets): ThisDevice {
        val now = { start.toEpochMilli() + testScheduler.currentTime }
        engine = FakeEngine(now)
        servers()
        return ThisDevice(platform.prefs, secrets, engine, backgroundScope, now, options = { LinkOptions(block = block) })
    }
    /** A Linux computer's "Block the internet without the VPN". */
    private var block = false

    /** Set up as pixel on Tokyo and Paris, and connected through Tokyo. */
    private suspend fun TestScope.connected(server: String = "Tokyo"): Pair<Store, ThisDevice> {
        val t = device()
        val s = store(); s.thisDevice = t
        s.importExported(listOf(exported("Tokyo", TOKYO), exported("Paris", PARIS)))
        t.setUp(s, "Tokyo", "pixel"); t.setUp(s, "Paris", "pixel")
        t.choose(t.entry(server)!!); t.connect(); advanceTimeBy(5_000)
        check("connected", t.link, LinkState.Connected)
        log.clear(); engine.log.clear()
        return s to t
    }

    private fun kept(server: String) = platform.secrets.get("this.$server")
    private fun sheet(s: Store, server: String, device: String) = DeviceSheetModel(Sheets(), s, server, device, s.live[server]!!)

    @Test fun setUpFetchesAndKeeps() = storeTest {
        val t = device(); val s = store(); s.thisDevice = t
        s.importExported(listOf(exported("Tokyo", TOKYO), exported("Paris", PARIS)))
        check("nothing yet", t.entry("Tokyo") to t.chosen, null to null)
        t.setUp(s, "Tokyo", "pixel")
        check("kept", kept("Tokyo"), tokyo.profile("pixel")); check("which", t.entry("Tokyo"), LinkEntry("Tokyo", "pixel")); check("chosen", t.chosen, LinkEntry("Tokyo", "pixel"))
        check("off until Connect", t.link to engine.log.size, LinkState.Off to 0); check("not fetching any more", t.fetching, null)
        t.connect(); runCurrent(); check("connects", t.link to engine.up, LinkState.Connected to tokyo.profile("pixel"))
        // one for each server: another device takes the place, also while it's connected
        t.setUp(s, "Tokyo", "tv"); runCurrent()
        check("one", t.profiles.toList(), listOf(LinkEntry("Tokyo", "tv"))); check("chosen follows", t.chosen, LinkEntry("Tokyo", "tv")); check("up", engine.up, tokyo.profile("tv"))
        t.setUp(s, "Paris", "pixel"); runCurrent()
        check("two servers, the first still up", listOf(t.profiles.size, t.chosen?.server, engine.up), listOf(2, "Tokyo", tokyo.profile("tv")))
        // its own names, no key among the settings, and all there after a new start
        val mine = platform.prefs.keys().filter { it.startsWith("this.") }.associateWith { platform.prefs.string(it) }
        check("settings", mine.keys, setOf("this.on", "this.clock", "this.chosen", "this.profiles")); check("no key", mine.values.none { WG_KEY in it!! }, true)
        val again = device(); check("again", again.profiles.toList() to again.chosen, t.profiles.toList() to t.chosen)
        again.connectAgain(started = false); runCurrent(); check("connects again without a store", engine.up, tokyo.profile("tv"))
    }

    @Test fun whatCantBeKeptChangesNothing() = storeTest {
        val full = object : Secrets by platform.secrets { var full = false; override fun set(account: String, value: String) { if (full) error("the disk is full"); platform.secrets.set(account, value) } }
        val t = device(full); val s = store()
        s.importExported(listOf(exported("Tokyo", TOKYO)))
        t.setUp(s, "Tokyo", "pixel"); val before = kept("Tokyo")
        suspend fun no(says: String) { val e = assertFailsWith<Exception> { t.setUp(s, "Tokyo", "tv") }; check(says, says in e.message!!, true); check("as it was", listOf(kept("Tokyo"), t.entry("Tokyo")?.device, t.fetching), listOf(before, "pixel", null)) }
        full.full = true; no("the disk is full"); full.full = false
        val real = connector.respondOn
        fun gives(name: String, text: String) { connector.respondOn = { c, x -> if ("--device" in x) ok(tar(name, text)) else real(c, x) } }
        gives("OpenVPN/tv.ovpn", "remote $TOKYO\n"); no("no WireGuard profile")
        gives("WireGuard/tv.conf", profile(TOKYO).replace("Address", "Jc = 4\nAddress")); no("stronger disguise")
        gives("WireGuard/tv.conf", profile(TOKYO).replace("Address", "PostUp = touch /tmp/x\nAddress")); no("can't be used here")
        connector.respondOn = real; walled = true; s.disconnect("Tokyo"); assertFailsWith<Exception> { t.setUp(s, "Tokyo", "tv") }; check("not reached", kept("Tokyo"), before)
        // the server was taken off the list while its profile was on the way
        walled = false; connector.takes = { if ("--device" in it) 5_000L else 0L }
        val j = launch { runCatching { t.setUp(s, "Tokyo", "tv") } }; runCurrent(); check("says which", t.fetching, "Tokyo"); s.thisDevice = t; s.remove("Tokyo"); j.join()
        check("nothing left", listOf(kept("Tokyo"), t.entry("Tokyo"), t.fetching), listOf(null, null, null))
    }

    @Test fun newKeysWhileConnected() = storeTest {
        val (s, t) = connected()
        engine.slow = 500
        val m = sheet(s, "Tokyo", "pixel"); m.rekey(); advanceTimeBy(slow / 2)
        check("wanted all the time", listOf(t.link, platform.prefs.string("this.on"), engine.up), listOf(LinkState.Connecting, "true", null))
        advanceTimeBy(slow / 2 + 2_500)
        check("off, new keys, fetched", log.take(2), listOf("new keys on Tokyo, VPN off", "fetched pixel")); check("then on again", engine.log, listOf("down $TOKYO", "up $TOKYO"))
        check("the new profile", engine.up to kept("Tokyo"), tokyo.profile("pixel") to tokyo.profile("pixel")); check("#2", "#2" in engine.up!!, true)
        check("connected", t.link to t.problem, LinkState.Connected to null); check("said", s.toast?.contains("has new keys"), true)
        check("Paris's is the one it was", kept("Paris"), paris.profile("pixel"))
        // what the sheet does next goes through the new tunnel, not over a connection from before it
        advanceTimeBy(5_000); check("no error in the sheet", m.filesError to m.rekeying, null to false)
        // (it waits for that)
        t.around(s, "Tokyo", listOf("pixel"), removes = false) { check("off", engine.up, null); KeysChange.Done }; check("on when it's over", engine.up, tokyo.profile("pixel"))
    }

    @Test fun newKeysWhileNotConnectedThroughIt() = storeTest {
        val (s, t) = connected("Paris")
        sheet(s, "Tokyo", "pixel").rekey(); advanceTimeBy(slow * 2)
        check("through Paris, which stays", log.take(2) to engine.log, listOf("new keys on Tokyo, VPN on", "fetched pixel") to emptyList<String>())
        check("the new profile is here", kept("Tokyo"), tokyo.profile("pixel"))
        // off: only fetched; and another device's keys are nothing to this one
        t.disconnect(); runCurrent(); sheet(s, "Tokyo", "pixel").rekey(); advanceTimeBy(slow * 2)
        check("still off", t.link to kept("Tokyo"), LinkState.Off to tokyo.profile("pixel"))
        t.choose(t.entry("Tokyo")!!); t.connect(); advanceTimeBy(3_000); engine.log.clear(); log.clear()
        sheet(s, "Tokyo", "tv").rekey(); advanceTimeBy(slow * 2)
        check("another's", engine.log to log.first(), emptyList<String>() to "new keys on Tokyo, VPN on")
    }

    @Test fun removedWhileConnected() = storeTest {
        val (s, t) = connected()
        check("removed", s.live["Tokyo"]!!.remove(listOf("tv", "pixel")), true); advanceTimeBy(5_000)
        check("off first", log.first(), "removed on Tokyo, VPN off"); check("off", listOf(t.link, engine.up, t.note, t.problem), listOf(LinkState.Off, null, null, null))
        check("forgotten", listOf(kept("Tokyo"), t.entry("Tokyo")), listOf(null, null)); check("Paris is next, not on", t.chosen to platform.prefs.string("this.on"), LinkEntry("Paris", "pixel") to "false")
        // another device's removal is nothing to this one
        t.connect(); advanceTimeBy(3_000); engine.log.clear(); s.live["Paris"]!!.remove(listOf("tv")); check("stays", engine.log to t.link, emptyList<String>() to LinkState.Connected)
    }

    @Test fun aRemovalThatWasRefused() = storeTest {
        val (s, t) = connected(); val real = connector.respondOn
        connector.respondOn = { c, x -> if ("vpn-remove-client" in x) ok("", 1, "vpn-remove-client: no\n") else real(c, x) }
        check("not", s.live["Tokyo"]!!.remove(listOf("pixel")), false); advanceTimeBy(3_000)
        check("connected as before", listOf(t.link, engine.up, t.problem), listOf(LinkState.Connected, tokyo.profile("pixel"), null))
        // of several, this one is gone though the command failed
        connector.respondOn = { c, x -> if ("vpn-remove-client" in x) { tokyo.devices.remove("pixel"); ok("", 1, "vpn-remove-client: half done\n") } else real(c, x) }
        check("not all", s.live["Tokyo"]!!.remove(listOf("pixel", "tv")), false); check("forgotten", t.entry("Tokyo") to t.link, null to LinkState.Off)
    }

    @Test fun aServerThatOnlyAnswersThroughTheVpn() = storeTest {
        val (s, t) = connected(); walled = true
        connector.loginTime = { 12_000L }
        val before = kept("Tokyo"); val m = sheet(s, "Tokyo", "pixel"); m.rekey(); advanceTimeBy(15_000)          // (12 seconds for one try; a profile isn't asked for as well)
        check("nothing was done", log.filter { "keys" in it }, emptyList<String>()); check("the old one again", listOf(t.link, engine.up, kept("Tokyo"), t.problem), listOf(LinkState.Connected, before, before, null))
        check("said", m.sheets.asking?.title, "The keys weren't replaced")
    }

    @Test fun anAnswerThatWasLost() = storeTest {
        val (s, t) = connected()
        // done all the same, and not done: what the server has is what counts
        val real = connector.respondOn; var done = true
        connector.respondOn = { c, x -> if ("vpn-rekey" in x) { if (done) real(c, x); throw SSHError.Closed } else real(c, x) }
        sheet(s, "Tokyo", "pixel").rekey(); advanceTimeBy(slow * 3)
        check("the new one", listOf(t.link, engine.up, "#2" in engine.up!!), listOf(LinkState.Connected, tokyo.profile("pixel"), true))
        done = false; sheet(s, "Tokyo", "pixel").rekey(); advanceTimeBy(slow * 3)
        check("the same one", listOf(t.link, engine.up, "#2" in engine.up!!), listOf(LinkState.Connected, tokyo.profile("pixel"), true))
        // nobody can say: the one it has is tried
        fails = { if ("--device" in it) SSHError.Timeout else null }
        sheet(s, "Tokyo", "pixel").rekey(); advanceTimeBy(slow * 3); check("connected", t.link to t.problem, LinkState.Connected to null)
    }

    @Test fun newKeysButNoNewProfile() = storeTest {
        val (s, t) = connected(); fails = { if ("--device" in it) SSHError.Timeout else null }
        sheet(s, "Tokyo", "pixel").rekey(); advanceTimeBy(slow * 3)
        check("off, not on with keys that are dead", listOf(t.link, engine.up, platform.prefs.string("this.on")), listOf(LinkState.Off, null, "false"))
        check("says why", t.problem?.startsWith("The keys were replaced, but the new profile didn't get here. "), true)
        t.connect(); check("said once", t.problem, null); runCurrent(); t.disconnect()
        fails = { null }; check("got", t.getAgain(s, "Tokyo"), true); check("and nothing to say", t.problem to t.link, null to LinkState.Off)
        t.connect(); advanceTimeBy(3_000); check("connected", t.link to engine.up, LinkState.Connected to tokyo.profile("pixel"))
    }

    private suspend fun TestScope.blocked(): Pair<Store, ThisDevice> {
        block = true
        val (s, t) = connected()
        engine.holdsBlock = true; t.optionsChanged(); advanceTimeBy(3_000); engine.log.clear()
        check("blocking", engine.blocked(), true)
        return s to t
    }

    @Test fun aBlockThatHasToBeLiftedIsSaidAndPutBack() = storeTest {
        val (s, t) = blocked()
        check("said before", (t.blockLifts(s, "Tokyo") != null) to t.blockLifts(s, "Paris"), true to null)
        check("got", t.getAgain(s, "Tokyo"), true); advanceTimeBy(3_000)
        check("on again with it", listOf(t.link, engine.blocked(), t.problem), listOf(LinkState.Connected, true, null))
        // not to be had: the old one, with the block
        fails = { if ("--device" in it) SSHError.Timeout else null }
        check("not", t.getAgain(s, "Tokyo"), false); advanceTimeBy(3_000)
        check("as it was", listOf(engine.up, engine.blocked()), listOf(tokyo.profile("pixel"), true))
        // new keys that don't get here: the old one stays up for the block's sake
        sheet(s, "Tokyo", "pixel").rekey(); advanceTimeBy(slow * 3)
        check("blocked still", listOf(engine.blocked(), engine.up != null), listOf(true, true))
        check("says why", t.problem?.startsWith("The keys were replaced"), true)
        // the password window closed for what would lift it: nothing is done, and nothing is asked again
        fails = { null }; engine.downRefused = true; engine.log.clear(); log.clear()
        check("quietly not", t.getAgain(s, "Tokyo"), false); advanceTimeBy(3_000)
        check("nothing", listOf(engine.log, log, engine.blocked()), listOf(emptyList<String>(), emptyList<String>(), true))
    }

    @Test fun removingThisDeviceOrItsServerKeepsTheBlock() = storeTest {
        val (s, t) = blocked()
        check("said before", (t.blockStays(s, "Tokyo", listOf("pixel")) != null) to t.blockStays(s, "Tokyo", listOf("tv")), true to null)
        t.around(s, "Tokyo", listOf("pixel"), removes = true) { check("still up", engine.up != null, true); KeysChange.Done }; advanceTimeBy(3_000)
        check("forgotten, not lifted", listOf(t.entry("Tokyo"), engine.log, engine.blocked(), t.link), listOf(null, emptyList<String>(), true, LinkState.Off))
    }

    @Test fun forgettingTheServerKeepsTheBlock() = storeTest {
        val (s, t) = blocked()
        s.remove("Tokyo"); advanceTimeBy(3_000)
        check("not lifted", listOf(engine.log, engine.blocked(), t.entry("Tokyo")), listOf(emptyList<String>(), true, null))
    }

    @Test fun whatIsPressedMeanwhileHolds() = storeTest {
        val (s, t) = connected()
        sheet(s, "Tokyo", "pixel").rekey(); advanceTimeBy(slow / 2); t.disconnect(); advanceTimeBy(slow * 2)
        check("Disconnect", listOf(t.link, engine.up, kept("Tokyo")), listOf(LinkState.Off, null, tokyo.profile("pixel")))
        t.connect(); advanceTimeBy(3_000); sheet(s, "Tokyo", "pixel").rekey(); advanceTimeBy(slow / 2); t.choose(t.entry("Paris")!!); advanceTimeBy(slow * 2)
        check("another server", listOf(t.link, engine.up, kept("Tokyo")), listOf(LinkState.Connected, paris.profile("pixel"), tokyo.profile("pixel")))
        t.choose(t.entry("Tokyo")!!); advanceTimeBy(3_000); sheet(s, "Tokyo", "pixel").rekey(); advanceTimeBy(slow / 2); t.connectAtStart(true); t.stopUsing(); advanceTimeBy(slow * 2)
        check("no VPN any more", listOf(t.link, engine.up, kept("Tokyo"), kept("Paris"), t.profiles.size, t.atStart), listOf(LinkState.Off, null, null, null, 0, false))
    }

    @Test fun getItsProfileAgain() = storeTest {
        val (s, t) = connected()
        tokyo.devices["pixel"] = 5          // (from another computer)
        engine.answers = false; advanceTimeBy(200_000); check("no answer", t.link, LinkState.NoAnswer)
        val real = connector.respondOn; connector.respondOn = { c, x -> real(c, x).also { if ("--device" in x) engine.answers = true } }
        check("got", t.getAgain(s, "Tokyo"), true); advanceTimeBy(2_000); check("connected with it", listOf(t.link, engine.up), listOf(LinkState.Connected, tokyo.profile("pixel")))
        // not to be had: on as it was, and why
        fails = { if ("--device" in it) SSHError.Timeout else null }; check("not", t.getAgain(s, "Tokyo"), false); advanceTimeBy(2_000)
        check("as it was", listOf(engine.up, t.problem), listOf(tokyo.profile("pixel"), SSHError.Timeout.message)); t.disconnect(); check("said once", t.problem, null)
        check("one it doesn't have", t.getAgain(s, "Berlin"), false)
    }

    @Test fun anotherDeviceTakesThePlaceMeanwhile() = storeTest {
        val (s, t) = connected(); t.disconnect(); runCurrent()
        connector.takes = { if ("--device" in it) 5_000L else 0L }
        val a = launch { t.setUp(s, "Tokyo", "tv") }; runCurrent(); val b = launch { t.getAgain(s, "Tokyo") }; a.join(); b.join()
        check("the one chosen last", t.entry("Tokyo") to kept("Tokyo"), LinkEntry("Tokyo", "tv") to tokyo.profile("tv"))
    }

    /** With the last profile gone, Connect away from Wi-Fi you trust goes off too: else its service and notification stay. */
    @Test fun whenTheLastProfileGoesWhatGoesWithStoppingGoesOff() = storeTest {
        val (s, t) = connected()
        var stopped = 0; t.whenStopped = { stopped++ }
        s.remove("Tokyo"); advanceTimeBy(3_000); check("one left", stopped to t.profiles.size, 0 to 1)
        s.live["Paris"]!!.remove(listOf("pixel")); advanceTimeBy(5_000); check("none left", stopped to t.profiles.size, 1 to 0)
    }

    @Test fun theSample() = storeTest {
        val t = device(); val s = store(demo = true); val server = s.servers[0].name
        t.setUp(s, server, "macbook-pro"); t.connect(); advanceTimeBy(3_000); check("works with its made-up profiles", t.link to t.chosen, LinkState.Connected to LinkEntry(server, "macbook-pro"))
    }

    /** The sample's servers may have the same names as the real ones: its buttons are nothing to the real connection. */
    @Test fun theSampleDoesntGetTheRealOne() = storeTest {
        val t = device()
        try {
            AppStore.get(); AppStore.thisDevice = t; check("the app", AppStore.get().thisDevice === t, true)
            AppStore.trySample(); check("the sample", AppStore.get().thisDevice, null)
            AppStore.leaveSample(); check("back", AppStore.get().thisDevice === t, true)
        } finally { AppStore.leaveSample(); AppStore.thisDevice = null }
    }

    @Test fun aLostDeviceThatIsThisOne() = storeTest {
        val (s, t) = connected()
        LostDeviceModel(Sheets(), s, "Tokyo", "pixel", s.live["Tokyo"]!!).start(); advanceTimeBy(slow * 3)
        check("off first", log.first(), "new keys on Tokyo, VPN off"); check("on again", listOf(t.link, engine.up, "#2" in engine.up!!), listOf(LinkState.Connected, tokyo.profile("pixel"), true))
    }

    @Test fun twoServersInARow() = storeTest {
        relayed = true
        val (s, t) = connected("Paris"); check("in through Tokyo", t.endpoint, "$TOKYO:443")
        sheet(s, "Tokyo", "pixel").rekey(); advanceTimeBy(slow * 4)
        check("off for both", log.filter { "keys" in it }, listOf("new keys on Tokyo, VPN off", "new keys on Paris, VPN off")); check("Paris's new one", listOf(t.link, engine.up), listOf(LinkState.Connected, paris.profile("pixel", TOKYO)))
        check("Tokyo's too", kept("Tokyo"), tokyo.profile("pixel"))
        s.live["Tokyo"]!!.remove(listOf("pixel")); advanceTimeBy(5_000)
        check("gone from both", listOf(t.link, engine.up, t.profiles.size, kept("Paris"), kept("Tokyo")), listOf(LinkState.Off, null, 0, null, null)); check("VPN off", log.last { "let go" in it }, "let go on Paris, VPN off")
    }

    @Test fun backToOneServer() = storeTest {
        relayed = true
        val (s, t) = connected("Paris"); s.relayOff(TwoServers.Way("pixel", "Tokyo", "Paris", TwoServers.State.ok))
        check("off first", log.first { "let go" in it }, "let go on Paris, VPN off"); check("gone there", t.entry("Paris") to t.link, null to LinkState.Off); check("still on Tokyo", t.entry("Tokyo")?.device, "pixel")
    }

    @Test fun theListOfServersChanges() = storeTest {
        val (s, t) = connected()
        val conf = kept("Tokyo")
        // renamed on the Mac: the same server under another name (the same host and key)
        s.importExported(listOf(exported("Osaka", TOKYO), exported("Paris", PARIS))); advanceTimeBy(3_000)
        if (s.server("Tokyo") == null) {
            check("goes along", listOf(kept("Osaka"), kept("Tokyo"), t.chosen, t.entry("Tokyo"), t.link, engine.up), listOf(conf, null, LinkEntry("Osaka", "pixel"), null, LinkState.Connected, conf))
            s.remove("Osaka"); advanceTimeBy(1_000)
        } else error("the import didn't rename it")
        check("removed here: off and forgotten", listOf(kept("Osaka"), t.link, engine.up, t.profiles.toList()), listOf(null, LinkState.Off, null, listOf(LinkEntry("Paris", "pixel"))))
    }
}
