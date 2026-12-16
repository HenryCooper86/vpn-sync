package local.vpnsync.model

import java.time.Instant
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import local.vpnsync.tr

// A server's own alerts (vpn-notify; shared/ServerAlerts.swift): what it says about them, and what the app sends to set
// them up. The address and its secrets go to the server over stdin (never in a command line, where other programs on the
// server and the phone can see them), aren't kept by the app, and can't be read back: to change them, set them up again.

/**
 * What a server says about its alerts: "NOTIFY on <kind> <label> <last sent> <last error>", then a
 * "WATCH <name> up|down …" for each server it watches and "HEARTBEAT <host> <last ok> <last error>".
 */
data class ServerAlerts(
    /** ntfy, telegram, webhook; empty: off. */
    val kind: String = "",
    val sent: Instant? = null,
    val error: String? = null,
    val watching: Set<String> = emptySet(),
    /** The host it fetches, never the whole address. */
    val heartbeat: String? = null,
    val heartbeatError: String? = null,
) {
    val kindName: String get() = when (kind) { "ntfy" -> "ntfy"; "telegram" -> "Telegram"; else -> tr("Webhook") }
    val isOn: Boolean get() = kind.isNotEmpty()
    /** One line for a card: "Off", "On, with ntfy". */
    val summary: String get() = if (isOn) tr("On, with %@", kindName) else tr("Off")

    companion object {
        fun parse(out: String): ServerAlerts? {
            var found: ServerAlerts? = null
            val watching = mutableSetOf<String>()
            var beat: String? = null
            var beatError: String? = null
            fun field(f: List<String>, i: Int): String? = f.getOrNull(i)
            fun problem(s: String?): String? = s?.takeIf { it != "-" && it.isNotEmpty() }
            for (line in out.split("\n").filter { it.isNotEmpty() }) {
                val f = line.split("\t")
                when (f.first()) {
                    "NOTIFY" -> if (found == null) {
                        val t = field(f, 4)?.let { swiftDouble(it) } ?: 0.0
                        found = if (field(f, 1) == "on") ServerAlerts(kind = field(f, 2) ?: "", sent = if (t > 0) Instant.ofEpochSecond(t.toLong()) else null, error = problem(field(f, 5)))
                                else ServerAlerts()
                    }
                    "WATCH" -> field(f, 1)?.let { watching += it }
                    "HEARTBEAT" -> { beat = field(f, 1); beatError = problem(field(f, 3)) }
                }
            }
            return found?.copy(watching = watching, heartbeat = beat, heartbeatError = beatError)
        }
    }
}

/** What the app sends to vpn-notify: the settings as JSON on stdin (`vpn-notify set`, `vpn-notify heartbeat set`). */
object AlertsSetup {
    enum class Kind(val raw: String) { ntfy("ntfy"), telegram("telegram"), webhook("webhook") }

    /** The language the server's messages are in: "zh-Hans" for a Chinese app, else "en" (the only two it has). */
    fun language(preferred: String?): String = if (preferred?.startsWith("zh") == true) "zh-Hans" else "en"

    /** A typed value as one line, without the spaces and breaks a paste brings. */
    fun line(s: String): String = s.trim().split(Regex("[\r\n\u0085  ]")).joinToString("")

    /** Whether what's typed can be sent: an https address (ntfy, webhook), or a bot token and a chat (Telegram). */
    fun ready(kind: Kind, address: String, token: String, chat: String): Boolean = when (kind) {
        Kind.telegram -> line(token).isNotEmpty() && line(chat).isNotEmpty()
        else -> line(address).startsWith("https://")
    }

    /** `vpn-notify set`'s input: {"kind", "label" (the server's name), "lang"} and, by kind, "url", "token", "chat". Null: not ready. */
    fun settings(kind: Kind, server: String, lang: String, address: String, token: String, chat: String): ByteArray? {
        if (!ready(kind, address, token, chat)) return null
        val d = sortedMapOf("kind" to kind.raw, "label" to server, "lang" to lang)
        when (kind) {
            Kind.telegram -> { d["token"] = line(token); d["chat"] = line(chat) }
            Kind.ntfy -> { d["url"] = line(address); d["token"] = line(token) }
            Kind.webhook -> d["url"] = line(address)
        }
        return json(d)
    }

    /** `vpn-notify heartbeat set`'s input: {"url"}. Null: not an https address. */
    fun heartbeat(address: String): ByteArray? {
        val a = line(address)
        if (!a.startsWith("https://") || a.codePointCount(0, a.length) <= 8 || a.any { it.isWhitespace() }) return null
        return json(mapOf("url" to a))
    }

    private fun json(d: Map<String, String>): ByteArray =
        JsonObject(d.mapValues { JsonPrimitive(it.value) }).toString().encodeToByteArray()
}
