package local.vpnsync.store

// What the iPhone keeps in UserDefaults, kept in Prefs under the same names, as JSON where it's structured:
// per server "ports.", "devices.", "labels.", "profileHashes.", "closedPorts.", "sshPort.", "here." + its name; this app's
// own "setup." (a setup whose end isn't known yet).

import kotlinx.serialization.KSerializer
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import kotlinx.serialization.json.Json
import local.vpnsync.platform.Prefs
import local.vpnsync.ssh.PortMemory

internal object Kept {
    val json = Json { ignoreUnknownKeys = true; explicitNulls = false }
    val strings: KSerializer<List<String>> = ListSerializer(String.serializer())
    val stringMap: KSerializer<Map<String, String>> = MapSerializer(String.serializer(), String.serializer())
    val intMap: KSerializer<Map<String, Int>> = MapSerializer(String.serializer(), Int.serializer())
    val hashes: KSerializer<Map<String, Map<String, String>>> = MapSerializer(String.serializer(), stringMap)

    /** What's kept about each server, under its name (moved on a rename, removed with it). */
    val perServer = listOf("profileHashes.", "ports.", "closedPorts.", "sshPort.", "here.", "devices.", "labels.", "setup.")
}

internal fun <T> Prefs.get(key: String, s: KSerializer<T>): T? =
    string(key)?.let { runCatching { Kept.json.decodeFromString(s, it) }.getOrNull() }

internal fun <T> Prefs.put(key: String, s: KSerializer<T>, value: T?) =
    setString(key, value?.let { Kept.json.encodeToString(s, it) })

/** The setting the SSH port that worked last on each network is kept under (as the iPhone's UserDefaults key). */
fun PortMemory.key(server: String): String = "sshPort.$server"

/** The SSH port that worked last for the server on this network. */
fun PortMemory.port(prefs: Prefs, server: String, network: String): Int? = prefs.get(key(server), Kept.intMap)?.get(network)

/** Remembers it; at most 30 networks per server (a new one after that starts over, a known one never does). */
fun PortMemory.set(prefs: Prefs, port: Int, server: String, network: String) {
    var d = prefs.get(key(server), Kept.intMap) ?: emptyMap()
    if (d[network] == port) return
    if (d.size >= 30 && d[network] == null) d = emptyMap()
    prefs.put(key(server), Kept.intMap, d + (network to port))
}

/**
 * After a rename: what's kept about the server under its old name goes to its new name (unless the new name has its
 * own already), and the server the wide layout has chosen (chosenServer) follows it.
 */
internal fun Prefs.moveKept(old: String, new: String, perServer: List<String> = Kept.perServer) {
    for (k in perServer) {
        val v = string(k + old)
        if (v != null && string(k + new) == null) setString(k + new, v)
        remove(k + old)
    }
    if (string("chosenServer") == old) setString("chosenServer", new)
}
