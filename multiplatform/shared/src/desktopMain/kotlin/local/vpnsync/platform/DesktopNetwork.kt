package local.vpnsync.platform

import java.io.File
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * The Wi-Fi's name on the desktop, where the system tells it cheaply: Linux `nmcli`, Windows `netsh wlan`, macOS
 * `networksetup`. Anything else (wired, no NetworkManager, Windows 11 or macOS keeping the name behind the
 * location permission) gives "". Each command runs off the UI thread with a short timeout, and never throws; the
 * answer is kept for a few seconds, since the app asks often.
 */
object DesktopNetwork {
    private const val TIMEOUT_MS = 1500L
    private const val KEEP_MS = 10_000L

    @Volatile private var last: Pair<Long, String>? = null

    suspend fun name(os: String): String = withContext(Dispatchers.IO) {
        last?.let { (at, name) -> if (System.currentTimeMillis() - at < KEEP_MS) return@withContext name }
        val name = try { ask(os) } catch (_: Throwable) { "" }
        last = System.currentTimeMillis() to name
        name
    }

    private fun ask(os: String): String = when (os) {
        "linux" -> run("nmcli", "-t", "-f", "active,ssid", "dev", "wifi")?.let { nmcli(it) } ?: ""
        "windows" -> run("netsh", "wlan", "show", "interfaces")?.let { netsh(it) } ?: ""
        "macos" -> {
            val dev = run("networksetup", "-listallhardwareports")?.let { wifiDevice(it) }
            dev?.let { d -> run("networksetup", "-getairportnetwork", d)?.let { networksetup(it) } } ?: ""
        }
        else -> ""
    }

    /** `nmcli -t -f active,ssid dev wifi`: "yes:Home\:5G" for the one it's on (`:` and `\` escaped). */
    fun nmcli(out: String): String {
        for (line in out.lines()) {
            if (!line.startsWith("yes:")) continue
            val sb = StringBuilder()
            var i = 4
            while (i < line.length) {
                val c = line[i]
                if (c == '\\' && i + 1 < line.length) { sb.append(line[i + 1]); i += 2 } else { sb.append(c); i++ }
            }
            return sb.toString().trim()
        }
        return ""
    }

    /** `netsh wlan show interfaces`: "    SSID                   : Home" (and "BSSID", which isn't it). */
    fun netsh(out: String): String {
        for (line in out.lines()) {
            val t = line.trim()
            if (!t.startsWith("SSID")) continue
            val colon = t.indexOf(':').takeIf { it > 0 } ?: continue
            if (t.substring(0, colon).trim() != "SSID") continue
            return t.substring(colon + 1).trim()
        }
        return ""
    }

    /** `networksetup -listallhardwareports`: the Device line after "Hardware Port: Wi-Fi" (or AirPort). */
    fun wifiDevice(out: String): String? {
        val lines = out.lines().map { it.trim() }
        for ((i, l) in lines.withIndex()) {
            if (l == "Hardware Port: Wi-Fi" || l == "Hardware Port: AirPort") {
                return lines.getOrNull(i + 1)?.removePrefix("Device:")?.trim()?.takeIf { Regex("[a-z]+[0-9]+").matches(it) }
            }
        }
        return null
    }

    /** `networksetup -getairportnetwork en0`: "Current Wi-Fi Network: Home", else a sentence saying it isn't on one. */
    fun networksetup(out: String): String {
        val line = out.lines().firstOrNull { it.startsWith("Current Wi-Fi Network: ") || it.startsWith("Current AirPort Network: ") }
        return line?.substringAfter(": ")?.trim() ?: ""
    }

    /** The command's output, or null when it isn't there, fails or takes too long. */
    internal fun run(vararg cmd: String, timeoutMs: Long = TIMEOUT_MS): String? {
        val p = try {
            ProcessBuilder(*cmd).redirectErrorStream(true).redirectInput(ProcessBuilder.Redirect.from(nullFile()))
                .apply { environment()["LC_ALL"] = "C" }.start()
        } catch (_: Exception) {
            return null
        }
        return try {
            val out = StringBuffer()
            val t = Thread {
                try { p.inputStream.bufferedReader().forEachLine { out.append(it).append('\n') } } catch (_: Exception) {}
            }.apply { isDaemon = true; start() }
            if (!p.waitFor(timeoutMs, TimeUnit.MILLISECONDS)) { p.destroyForcibly(); return null }
            t.join(200)
            if (p.exitValue() != 0) null else out.toString()
        } catch (_: Exception) {
            p.destroyForcibly()
            null
        }
    }

    private fun nullFile() = File(if (System.getProperty("os.name").lowercase().contains("win")) "NUL" else "/dev/null")
}
