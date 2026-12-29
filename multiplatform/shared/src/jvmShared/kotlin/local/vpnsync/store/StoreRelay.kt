// Two Servers in a Row, over this app's own SSH to both servers, in the order vpn-sync two-servers follows (two_cmd):
// the way out says where it is, the way in passes on to it, the way in's cloud firewall lets the new port in, then the
// device is made on the way out. Turning it off goes the other way round.
package local.vpnsync.store

import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.withContext
import local.vpnsync.link.KeysChange
import local.vpnsync.link.changingKeys
import local.vpnsync.model.ServerPort
import local.vpnsync.model.StoreError
import local.vpnsync.model.TwoServers
import local.vpnsync.model.answerLost
import local.vpnsync.model.shellQuoted
import local.vpnsync.tr

/** What a change left behind: how things are now, and what became of a port in the cloud firewall. */
data class RelayChange(val two: TwoServers, val said: String? = null)

/** A vpn-relay command; what status says comes with the servers by their names here. */
private suspend fun Store.relay(server: String, command: String, args: List<String> = emptyList(), timeout: Int = 30): String {
    val out = newTool(server, "vpn-relay", command, args.joinToString(" ") { shellQuoted(it) }, timeout = timeout)
    return if (command == "status") TwoServers.localNames(out, servers, ddnsNames) else out
}

/** vpn-relay status on a way in. Nothing: tools from before there was this. [lost]: it couldn't be asked, also a second time. */
private class WayIn(val out: String? = null, val lost: Boolean = false)

private suspend fun Store.wayIn(server: String): WayIn {
    var waited = false
    while (true) {
        try { return WayIn(relay(server, "status")) }
        catch (e: CancellationException) { throw e }
        catch (e: StoreError.Failed) { return WayIn() }
        catch (e: Exception) {
            if (waited) return WayIn(lost = true)
            waitForTools(server, 120)
            waited = true
        }
    }
}

/**
 * [devices] were removed on [server] or got new keys there: they may go on from it to another server, where their keys
 * still work. The way in keeps the record (its FIRST rows, and LEFT rows for removed ones), so this is asked whatever
 * became of the command's answer. The same is done on the other server; returns what couldn't be, or couldn't be known,
 * to be said with the result. New keys that weren't made for sure ([made] false) are only said. As vpn-sync's two_after.
 */
suspend fun Store.followRelayed(server: String, devices: List<String>, rekey: Boolean, made: Boolean = true): String? = withContext(main) {
    val here = wayIn(server)
    if (here.lost) return@withContext devices.joinToString(" ") { tr("%@ didn't say whether %@ goes on to another server, where its keys would still work.", server, it) }
    val kind = if (rekey) "FIRST" else "LEFT"
    val left = mutableListOf<String>()
    for (f in rows(here.out.orEmpty())) {
        if (f[0] != kind || f.size < 3 || f[1] !in devices) continue
        val device = f[1]
        val other = f[2]
        // (the name is a server's word: only ever looked up among this app's own, and what goes to a shell is quoted)
        val known = server(other) != null
        val done = known && made && if (rekey) rekeyed(other, device) else letGo(other, device) == true
        if (done && !rekey) attempt { relay(server, "settled", listOf(device), timeout = 60) }
        if (known && made) live[other]?.let { it.refreshDevices(); it.refreshUsage() }
        if (!done) left += tr("%@ also comes out of %@, where its keys still work. Do the same there.", device, other)
    }
    left.joinToString(" ").ifEmpty { null }
}

private suspend fun Store.rekeyed(exit: String, device: String): Boolean {
    var done = false
    changingKeys(exit, listOf(device), removes = false) {
        done = attempt { newTool(exit, "vpn-rekey", shellQuoted(device), timeout = 180).lines().any { it == "REKEYED=$device" } } == true
        if (done) KeysChange.Done else KeysChange.Unsure
    }
    return done
}

/**
 * The way out lets go of [device]: true when it isn't there any more, null when it couldn't be asked. False (HERE): one that
 * was there for itself stays there, keys and all, and only its owner can say whether it goes.
 */
private suspend fun Store.letGo(exit: String, device: String): Boolean? {
    var gone: Boolean? = null
    changingKeys(exit, listOf(device), removes = true) {
        gone = attempt { rows(relay(exit, "unvia", listOf(device), timeout = 180)).none { it.size >= 2 && it[0] == "HERE" && it[1] == device } }
        if (gone == true) KeysChange.Done else KeysChange.Unsure
    }
    return gone
}

private suspend fun <T> attempt(what: suspend () -> T): T? =
    try { what() } catch (e: CancellationException) { throw e } catch (_: Exception) { null }

private fun rows(out: String): List<List<String>> = out.lines().map { it.split("\t") }
/** The ports a way in passes on from, as its status lists them. */
private fun relayPorts(out: String): Set<Int> = rows(out).filter { it[0] == "RELAY" && it.size >= 5 }.mapNotNull { it[1].toIntOrNull() }.toSet()
private fun passesOn(out: String, device: String, exit: String) = rows(out).any { it == listOf("FIRST", device, exit) }

/** Which devices go through [server] and another one. A way out that doesn't answer is "unknown", not an error. */
suspend fun Store.twoServers(server: String): TwoServers = withContext(main) {
    val mine = relay(server, "status")
    val exits = mutableMapOf<String, String>()
    for (exit in TwoServers.exits(mine)) {
        if (server(exit) == null) continue
        attempt { relay(exit, "where") + "\n" + relay(exit, "status") }?.let { exits[exit] = it }
    }
    TwoServers.join(mine, server, exits)
}

/** Closes what the way in no longer passes on from. */
private suspend fun Store.closeRelayPorts(entry: String, ports: Set<Int>): String? =
    ports.mapNotNull { portFirewall(entry, ServerPort("relay", "udp", it), open = false) }.joinToString(" ").ifEmpty { null }

/** [device] goes in through [entry] and out through [exit]. */
suspend fun Store.relayOn(entry: String, device: String, exit: String): RelayChange = withContext(main) {
    val before = relay(entry, "status")
    val place = rows(relay(exit, "where")).firstOrNull { it[0] == "WHERE" && it.size >= 3 }
        ?: throw StoreError.Failed(tr("The server's answer couldn't be read."))
    val pass = listOf(device, exit, place[1], place[2])
    // (an earlier device of that name that was removed on the way in, and not where it came out: now)
    followRelayed(entry, listOf(device), rekey = false)
    val passed = try { relay(entry, "pass", pass, timeout = 300) } catch (e: Exception) {
        // (a lost answer: once it's free again it's asked once more, which changes nothing that was done)
        if (e is CancellationException || !answerLost(e)) throw e
        waitForTools(entry, 120)
        relay(entry, "pass", pass, timeout = 300)
    }
    val at = rows(passed).firstOrNull { it[0] == "PASS" && it.size >= 3 }
    val port = at?.get(1)?.toIntOrNull() ?: throw StoreError.Failed(tr("The server's answer couldn't be read."))
    val opened = port !in relayPorts(before)
    // (with a provider it's asked every time: an opening that failed before is tried again)
    var said = if (opened || cloud(entry) != null) portFirewall(entry, ServerPort("relay", "udp", port), open = true) else null
    try {
        relay(exit, "via", listOf(device, entry, at[2], at[1]), timeout = 300)
    } catch (e: CancellationException) { throw e } catch (e: Exception) {
        var done = false
        var known = true
        if (answerLost(e)) {
            waitForTools(exit, 120)
            val there = attempt { relay(exit, "status") }
            known = there != null
            done = there != null && rows(there).any { it.size >= 5 && it.subList(0, 5) == listOf("SECOND", device, entry, at[2], at[1]) }
        }
        if (!done) {
            // (one that went this same way before stays as it was; so does one the way out can't be asked about)
            if (known && !passesOn(before, device, exit)) {
                val after = attempt { relay(entry, "unpass", listOf(device), timeout = 120); relay(entry, "status") }
                if (after != null && opened && port !in relayPorts(after)) closeRelayPorts(entry, setOf(port))
            }
            throw e
        }
    }
    // a port nobody uses any more (the device went out through another one before)
    val now = relay(entry, "status")
    closeRelayPorts(entry, relayPorts(before) - relayPorts(now))?.let { said = listOfNotNull(said, it).joinToString(" ") }
    RelayChange(twoServers(entry), said)
}

/**
 * Back to one server: the way out lets go of the device first, then the way in. [way]'s own way out is used when the way
 * in lists none any more, so that a record left on the way out can be cleared too.
 */
suspend fun Store.relayOff(way: TwoServers.Way): RelayChange = withContext(main) {
    val entry = way.entry
    val device = way.device
    if (server(entry) == null) {
        // said on the way out, about a way in that's gone: what's left there can still go
        val missing = tr("%@ isn't in your list of servers.", entry)
        if (server(way.exit) == null) throw StoreError.Failed(missing)
        relay(way.exit, "unvia", listOf(device), timeout = 180)
        return@withContext RelayChange(attempt { twoServers(way.exit) } ?: TwoServers(), missing)
    }
    val before = relay(entry, "status")
    val exit = rows(before).firstOrNull { it[0] == "FIRST" && it.size >= 3 && it[1] == device }?.get(2) ?: way.exit
    // (a way out that can't be reached keeps its profile, which leads nowhere once the way in has let go: it's said)
    val gone = server(exit) != null && letGo(exit, device) != null
    val stays = if (gone) null else tr("%@ stays as it is on %@: remove it there later.", device, exit)
    try { relay(entry, "unpass", listOf(device), timeout = 180) } catch (e: Exception) {
        if (e is CancellationException || !answerLost(e)) throw e
        waitForTools(entry, 120)
        val there = attempt { relay(entry, "status") }
        if (there == null || rows(there).any { it.size >= 3 && it[0] == "FIRST" && it[1] == device }) throw e
    }
    val now = relay(entry, "status")
    val closed = closeRelayPorts(entry, relayPorts(before) - relayPorts(now))
    RelayChange(twoServers(entry), listOfNotNull(stays, closed).joinToString(" ").ifEmpty { null })
}
