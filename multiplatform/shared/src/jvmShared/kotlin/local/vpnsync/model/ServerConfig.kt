package local.vpnsync.model

import kotlinx.serialization.Serializable
import local.vpnsync.tr

// A saved server, and the choices made from the saved servers (who is jumped through, what an import
// replaces).

/**
 * A server in the file the Mac exports (ServerBundle). A stand-in with the fields ServerList.merge reads:
 * ServerBundle itself (its crypto and file format) is ported elsewhere and should take this over.
 */
@Serializable
data class ExportedServer(
    val name: String,
    val host: String,
    val user: String,
    val port: Int,
    val jump: String? = null,          // another exported server's name
    val privateIP: String? = null,     // this server's address as seen from the jump server
    val lastIP: String? = null,
    val hostKey: String,        // "ssh-ed25519 AAAA…"
    val key: String,            // OpenSSH private key (PEM text)
    val altPort: Int? = null,   // SSH's second port (vpn-ssh-port)
    val region: String? = null, // Lightsail region and instance name, for Start/Stop Server
    val instance: String? = null,
    val provider: String? = null,    // hetzner, digitalocean or vultr, and the provider's id for it (1.7.0)
    val providerID: String? = null,
)

@Serializable
data class ServerConfig(
    val name: String,
    val host: String,
    val user: String,
    val port: Int,
    val jump: String? = null,
    val privateIP: String? = null,
    val lastIP: String? = null,
    val hostKey: String,
    val region: String? = null,      // Lightsail, for Start/Stop Server
    val instance: String? = null,
    val altPort: Int? = null,        // SSH's second port (vpn-ssh-port)
    val provider: String? = null,    // hetzner, digitalocean or vultr (none: Lightsail when there is a region)
    val providerID: String? = null,  // the server's id at that provider
) {
    val id: String get() = name
    /** Shown under the name: the address the phone connects to. */
    val address: String get() = lastIP ?: host
    /** The addresses to try, in order: the last known IP, then the configured host. */
    val hosts: List<String> get() {
        val out = mutableListOf<String>()
        for (h in listOfNotNull(lastIP, host)) if (h !in out) out.add(h)
        return out
    }
}

/** The jump server to go through first, and the address to ask it for. */
data class JumpTo(val name: String, val ip: String)
/** A server the Mac renamed: what it was called here, and what it's called now. */
data class Renamed(val old: String, val new: String)
/** The saved servers after an import, and the renames it found. */
data class MergeResult(val servers: List<ServerConfig>, val renamed: List<Renamed>)

object ServerList {
    /**
     * The jump server to go through first, and the address to ask it for: only when the server has both,
     * the jump server is saved too, and it doesn't (through others) jump back to this one.
     */
    fun jump(name: String, servers: List<ServerConfig>): JumpTo? {
        val s = servers.firstOrNull { it.name == name } ?: return null
        val j = s.jump ?: return null
        val ip = s.privateIP ?: return null
        if (j == name || servers.none { it.name == j } || jumpsInACircle(name, servers)) return null
        return JumpTo(j, ip)
    }

    /** A jump server that (through others) jumps back: each would wait for the other's connection forever. */
    fun jumpsInACircle(name: String, servers: List<ServerConfig>): Boolean {
        val seen = mutableSetOf(name)
        var next = servers.firstOrNull { it.name == name }?.jump
        while (next != null) {
            val j: String = next
            if (j in seen) return true
            seen.add(j); next = servers.firstOrNull { it.name == j }?.jump
        }
        return false
    }

    /**
     * The saved servers after an import (same name: replaced), sorted, and the old names it replaced
     * because the Mac renamed the server.
     */
    fun merge(saved: List<ServerConfig>, imported: List<ExportedServer>): MergeResult {
        val servers = saved.toMutableList()
        val renamed = mutableListOf<Renamed>()
        for (e in imported) {
            val cfg = ServerConfig(e.name, e.host, e.user, e.port, e.jump, e.privateIP, e.lastIP, e.hostKey,
                e.region, e.instance,
                e.altPort ?: servers.firstOrNull { it.name == e.name && it.hostKey == e.hostKey }?.altPort,
                e.provider, e.providerID)
            // the same server under an old name (renamed on the Mac): same host key and the same
            // Lightsail instance, provider and provider id, or address. It's replaced, not kept next to the new name.
            // (not one that's in the file itself: one machine may be there twice)
            for (old in servers.toList()) {
                if (old.name != e.name && old.hostKey == e.hostKey && imported.none { it.name == old.name }
                    && ((old.instance != null && old.instance == e.instance)
                        || (old.provider != null && old.provider == e.provider && old.providerID != null && old.providerID == e.providerID)
                        || old.host == e.host)) {
                    renamed.add(Renamed(old.name, e.name))
                    servers.removeAll { it.name == old.name }
                }
            }
            val i = servers.indexOfFirst { it.name == e.name }
            if (i >= 0) servers[i] = cfg else servers.add(cfg)
        }
        servers.sortWith { a, b -> localizedStandardCompare(a.name, b.name) }
        return MergeResult(servers, renamed)
    }

    /**
     * After a rename (merge's `renamed`): what's kept about the server in the settings under its name goes to its new
     * name (each of `perServer`, "ports." and the others, unless the new name has its own already), and the server the
     * iPad has chosen (chosenServer) follows it. `d` is the settings store, key to value.
     */
    fun moveKept(old: String, new: String, perServer: List<String>, d: MutableMap<String, Any?>) {
        for (k in perServer) {
            val v = d[k + old]
            if (v != null && d[k + new] == null) d[k + new] = v
            d.remove(k + old)
        }
        if (d["chosenServer"] == old) d["chosenServer"] = new
    }
}

sealed class StoreError(message: String) : Exception(message) {
    class UnknownServer(val server: String) : StoreError(tr("No server named %@.", server))
    class NoKey(val server: String) : StoreError(tr("The key for %@ is missing; import the servers again.", server))
    class Failed(val reason: String) : StoreError(reason)
}

/** A name as one word of a remote command, whatever is in it. */
fun shellQuoted(s: String): String = "'" + s.replace("'", "'\\''") + "'"

/** The tool isn't on the server, or is older than this command of it and answered with its own usage. */
fun CommandResult.tooOld(tool: String, command: String): Boolean {
    val all = stderr + "\n" + text
    if (code == 127 || all.contains("command not found") || all.contains("/usr/local/sbin/$tool: No such file")) return true
    return code == 64 && all.contains("$tool ") && !all.contains("$tool $command")
}

/** What a tool said when it failed, without its own name in front. */
fun CommandResult.reason(tool: String): String {
    val t = (if (stderr.isEmpty()) text else stderr).split("\n").filter { it.isNotEmpty() }.takeLast(2).joinToString(" ")
    return if (code < 0) SSHError.Closed.message ?: ""
    else if (t.isEmpty()) tr("The server said no (exit %lld).", code)
    else t.replace("$tool: ", "")
}

fun toolsTooOld(server: String): String = tr("%@'s tools are too old for this. Run Set Up for it on the Mac.", server)
