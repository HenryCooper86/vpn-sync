// Two Servers in a Row, over this app's own SSH to both servers, in the order vpn-sync two-servers follows (two_cmd):
// the way out says where it is, the way in passes on to it, the way in's cloud firewall lets the new port in, then the
// device is made on the way out. Turning it off goes the other way round.
package local.vpnsync.store

import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.withContext
import local.vpnsync.model.ServerPort
import local.vpnsync.model.StoreError
import local.vpnsync.model.TwoServers
import local.vpnsync.model.answerLost
import local.vpnsync.model.shellQuoted
import local.vpnsync.tr

/** What a change left behind: how things are now, and what became of a port in the cloud firewall. */
data class RelayChange(val two: TwoServers, val said: String? = null)

private suspend fun Store.relay(server: String, command: String, args: List<String> = emptyList(), timeout: Int = 30): String =
    newTool(server, "vpn-relay", command, args.joinToString(" ") { shellQuoted(it) }, timeout = timeout)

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
    val passed = try { relay(entry, "pass", pass, timeout = 300) } catch (e: Exception) {
        // (a lost answer: once it's free again it's asked once more, which changes nothing that was done)
        if (e is CancellationException || !answerLost(e)) throw e
        waitForTools(entry, 120)
        relay(entry, "pass", pass, timeout = 300)
    }
    val at = rows(passed).firstOrNull { it[0] == "PASS" && it.size >= 3 }
    val port = at?.get(1)?.toIntOrNull() ?: throw StoreError.Failed(tr("The server's answer couldn't be read."))
    val opened = port !in relayPorts(before)
    var said = if (opened) portFirewall(entry, ServerPort("relay", "udp", port), open = true) else null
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

/** Back to one server: the way out lets go of the device first, then the way in. */
suspend fun Store.relayOff(entry: String, device: String): RelayChange = withContext(main) {
    val before = relay(entry, "status")
    val exit = rows(before).firstOrNull { it[0] == "FIRST" && it.size >= 3 && it[1] == device }?.get(2)
    // (a way out that can't be reached keeps its profile, which leads nowhere once the way in has let go)
    if (exit != null && server(exit) != null) attempt { relay(exit, "unvia", listOf(device), timeout = 180) }
    try { relay(entry, "unpass", listOf(device), timeout = 180) } catch (e: Exception) {
        if (e is CancellationException || !answerLost(e)) throw e
        waitForTools(entry, 120)
        val there = attempt { relay(entry, "status") }
        if (there == null || rows(there).any { it.size >= 3 && it[0] == "FIRST" && it[1] == device }) throw e
    }
    val now = relay(entry, "status")
    val said = closeRelayPorts(entry, relayPorts(before) - relayPorts(now))
    RelayChange(twoServers(entry), said)
}
