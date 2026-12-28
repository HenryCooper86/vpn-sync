package local.vpnsync.link

import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import local.vpnsync.platform.Prefs
import local.vpnsync.tr

/** Where the part that runs as root and what it says are; [root] is "/", or a folder of the tests'. */
class LinuxPaths(root: File = File("/")) {
    val folder = File(root, "usr/lib/vpn-sync-link")
    val helper = File(folder, "vpn-sync-link")
    /** Left by the install from here (the .tar.gz): what a package brought is the package's. */
    val fromArchive = File(folder, "from-archive")
    val policy = File(root, "usr/share/polkit-1/actions/local.vpnsync.link.policy")
    val units = File(root, "etc/systemd/system")
    /** What NetworkManager runs when the network is another (a package has it in /usr/lib/NetworkManager). */
    val dispatcher = File(root, "etc/NetworkManager/dispatcher.d/90-vpn-sync-link")
    val networkManager = File(root, "run/NetworkManager")
    val tunnel = File(root, "sys/class/net/vpnsync")
    val status = File(root, "run/vpn-sync-link/status")
}

/** What /run/vpn-sync-link/status says, there from `up` to `down`. */
data class HelperStatus(val block: Boolean, val peer: String, val since: Long?)

/** Which network this computer is on, as the helper sees it. */
data class Here(
    /** A Wi-Fi's name in hex, as it's kept and compared: it can have any byte in it. */
    val net: Net,
    /** Another VPN has the way out. */
    val anotherVpn: Boolean,
    /** The helper connects and disconnects by itself when the network is another. */
    val atWork: Boolean,
)

/**
 * This computer's tunnel on Linux: the helper `vpn-sync-link` (desktopApp/linux/link), run with pkexec, does what needs
 * root. The profile goes in on its stdin, never in an argument or a file. Whether it's there and how much went through
 * it is read without root: /sys and the helper's status file. The tunnel and the block outlive this app.
 */
class LinuxLink(
    private val prefs: Prefs,
    val paths: LinuxPaths = LinuxPaths(),
    /** What runs a command as root; the tests put a script of their own here. */
    private val pkexec: List<String> = listOf("pkexec"),
    /** What runs the helper as the person themself, for what needs no root: nothing, or the tests' script. */
    private val plain: List<String> = emptyList(),
    /** The helper's files as this copy of the app carries them, to install and compare with. */
    private val bundled: (String) -> ByteArray? = { LinuxLink::class.java.getResourceAsStream("/linux-link/$it")?.use { s -> s.readBytes() } },
    private val now: () -> Long = System::currentTimeMillis,
    private val io: CoroutineContext = Dispatchers.IO,
) : LinkEngine {
    private class Ran(val code: Int, val said: String)
    /** (One helper at a time, in the order asked: they would wait for each other anyway, and one may delete another.) */
    private val one = Mutex()

    // MARK: whether it can

    /** The helper is there; one that was installed from here is also the one this copy carries (an update brings another). */
    override fun allowed(): Boolean = paths.helper.isFile && (!paths.fromArchive.exists() || current())

    private fun current(): Boolean = FILES.all { (name, at) ->
        val mine = bundled(name) ?: return@all true
        val there = at(paths)
        there.isFile && there.length() == mine.size.toLong() && there.readBytes().contentEquals(mine)
    }

    /** What the card says before the password is asked for, or null when nothing is to be installed. */
    fun installNote(): String? = when {
        allowed() -> null
        paths.helper.isFile -> tr("Your password is needed once to update the part that connects.")
        else -> tr("Your password is needed once to install the part that connects.")
    }

    /** Installs the helper (the .tar.gz; a package brings it itself), with the password. */
    override suspend fun ask(): Boolean {
        if (allowed()) return true
        val script = installScript() ?: throw LinkFailed(LinkFailed.Why.Other, sentence = tr("This copy of VPN Sync doesn't have the part that connects. Install VPN Sync from its .deb, .rpm or .tar.gz."))
        val r = run(listOf("/bin/sh", "-s"), script)
        if (r.code == DISMISSED) throw LinkFailed(LinkFailed.Why.Dismissed)
        if (r.code != 0 || !allowed()) throw LinkFailed(LinkFailed.Why.Other, sentence = if (r.code == NO_PKEXEC) noPkexec() else tr("The part that connects couldn't be installed."))
        return true
    }

    /** A root shell's script with the files in it, so that nothing a program of this user's could change is read as root. */
    private fun installScript(): String? {
        val out = StringBuilder()
        out.append("set -eu\numask 022\n")
        out.append("# what a package brought stays the package's\n")
        out.append("[ ! -e /usr/lib/vpn-sync-link/vpn-sync-link ] || [ -e /usr/lib/vpn-sync-link/from-archive ] || exit 0\n")
        out.append("d=\$(mktemp -d)\ntrap 'rm -rf \"\$d\"' EXIT\n")
        for ((name, _) in FILES) {
            val text = bundled(name)?.decodeToString() ?: return null
            if (!text.endsWith("\n") || "\n$END\n" in text) return null
            out.append("cat > \"\$d/$name\" <<'$END'\n").append(text).append("$END\n")
        }
        out.append("mkdir -p /usr/lib/vpn-sync-link /usr/share/polkit-1/actions /etc/systemd/system /etc/NetworkManager/dispatcher.d\n")
        out.append(": > /usr/lib/vpn-sync-link/from-archive\n")
        out.append("install -m 755 \"\$d/vpn-sync-link\" /usr/lib/vpn-sync-link/vpn-sync-link\n")
        out.append("install -m 644 \"\$d/local.vpnsync.link.policy\" /usr/share/polkit-1/actions/\n")
        out.append("install -m 644 \"\$d/vpn-sync-link.service\" \"\$d/vpn-sync-link-block.service\" /etc/systemd/system/\n")
        out.append("install -m 755 \"\$d/90-vpn-sync-link\" /etc/NetworkManager/dispatcher.d/90-vpn-sync-link\n")
        out.append("! command -v systemctl > /dev/null || systemctl daemon-reload || true\n")
        return out.toString()
    }

    // MARK: up and down

    override suspend fun up(profile: String, options: LinkOptions) {
        val args = buildList { add(paths.helper.path); add("up"); if (options.block) add("--block"); if (options.atStart) add("--start") }
        val was = held
        held = true          // (from here on there may be something to take down, also if the app ends meanwhile)
        val r = run(args, profile)
        seen()
        if (r.code == 0) { given = Given(profile, options); return }
        if (given == null) given = Given("", options)          // (it may have this one now, or the one from before)
        if (r.code == DISMISSED) { held = was; throw LinkFailed(LinkFailed.Why.Dismissed) }
        if (!isUp() && status() == null) held = false
        if (r.code == NAME_NOT_FOUND) throw LinkFailed(LinkFailed.Why.NoName)
        throw LinkFailed(LinkFailed.Why.Other, sentence = sentence(r))
    }

    override suspend fun down() {
        // (nothing there, and nothing left to connect at the start: no question for that)
        if (!isUp() && status() == null && !held) return
        val r = run(listOf(paths.helper.path, "down"))
        seen()
        if (r.code == 0) { held = false; return }
        if (r.code == DISMISSED) throw LinkFailed(LinkFailed.Why.Dismissed)
        // (no helper, and nothing it left: an app that was removed and put back)
        if (!paths.helper.isFile && !isUp()) { held = false; return }
        throw LinkFailed(LinkFailed.Why.Other, sentence = tr("It couldn't be disconnected. (%@)", r.said.ifEmpty { "${r.code}" }))
    }

    /** (The helper takes the status away with the tunnel; one that went by itself leaves it.) */
    override fun ended(): Boolean = (!isUp() && status() == null).also { if (it) held = false }

    /** The tunnel went by itself (the computer is shutting down or asleep): connecting at the start stays set. */
    override suspend fun lost() {}

    override suspend fun startAtBoot(yes: Boolean) {
        val r = when {
            isUp() -> run(listOf(paths.helper.path, "start", if (yes) "on" else "off"))
            // (off, with a tunnel that went by itself: what the computer still has to connect with goes)
            !yes && held && !blocked() -> return down()
            else -> return
        }
        if (r.code == DISMISSED) throw LinkFailed(LinkFailed.Why.Dismissed)
        if (r.code != 0) throw LinkFailed(LinkFailed.Why.Other, sentence = sentence(r))
    }

    // MARK: Wi-Fi that is trusted

    private data class Given(val profile: String, val options: LinkOptions)
    /** What the helper has to connect with by itself, as far as this run of the app knows: null when it did nothing yet. */
    private var given: Given? = null
    /** Whether the helper was given something else than [profile] to connect with. */
    fun outdated(profile: String, options: LinkOptions): Boolean = given != Given(profile, options)

    /**
     * The helper connects on every network but the Wi-Fi of these [names] (in hex), with [profile] when nothing is up, and
     * disconnects on those; also with the app closed. Nothing is connected by this itself. Throws [LinkFailed].
     */
    suspend fun trust(names: List<String>, profile: String, options: LinkOptions) {
        val args = buildList { add(paths.helper.path); add("trust"); add("on"); if (options.block) add("--block"); if (options.atStart) add("--start") }
        asked(run(args, names.joinToString("") { "$it\n" } + profile))
        given = Given(profile, options)
    }

    suspend fun trustNothing() = asked(run(listOf(paths.helper.path, "trust", "off")))

    private fun asked(r: Ran) {
        if (r.code == DISMISSED) throw LinkFailed(LinkFailed.Why.Dismissed)
        if (r.code != 0) throw LinkFailed(LinkFailed.Why.Other, sentence = sentence(r))
    }

    /** Which network this is, asked without root; null when it can't be known, as without NetworkManager. */
    suspend fun here(): Here? = withContext(io) {
        val p = try { ProcessBuilder(plain + paths.helper.path + "here").redirectError(ProcessBuilder.Redirect.DISCARD).start() } catch (_: IOException) { return@withContext null }
        val said = try { p.outputStream.close(); p.inputStream.bufferedReader().readText() } catch (_: IOException) { "" }
        if (!p.waitFor(30, TimeUnit.SECONDS)) { p.destroy(); return@withContext null }
        if (p.exitValue() != 0) return@withContext null
        val v = said.lines().filter { '\t' in it }.associate { it.substringBefore('\t') to it.substringAfter('\t') }
        val net = v["NET"] ?: return@withContext null
        Here(
            when { net.startsWith("wifi:") -> Net.Wifi(net.removePrefix("wifi:").ifEmpty { null }); net.isEmpty() -> Net.None; else -> Net.Other },
            anotherVpn = v["VPN"] == "yes", atWork = v["AWAY"] == "yes",
        )
    }

    /** Whether NetworkManager may be here: without it nobody tells the helper that the network is another. */
    fun networkManager(): Boolean = paths.networkManager.isDirectory

    /** Stop Using the VPN on This Computer, on a copy from the .tar.gz: what was installed from here goes again. */
    suspend fun removeInstalled() {
        if (!paths.fromArchive.exists() || !paths.helper.isFile) return
        if (run(listOf(paths.helper.path, "remove")).code == 0) held = false
    }

    /** Whether the helper may still have a tunnel, a block or a connection at the start of ours. */
    private var held: Boolean
        get() = prefs.bool(HELD) == true
        set(v) = prefs.setBool(HELD, v)

    // MARK: how it is

    override fun isUp(): Boolean = paths.tunnel.exists()
    override fun blocked(): Boolean = status()?.block == true
    override fun probesInside(): Boolean = isUp() || blocked()

    fun status(): HelperStatus? {
        val lines = try { paths.status.readLines() } catch (_: IOException) { return null }
        val v = lines.filter { '=' in it }.associate { it.substringBefore('=') to it.substringAfter('=') }
        return HelperStatus(v["block"] == "yes", v["peer"].orEmpty(), v["since"]?.toLongOrNull()?.times(1000))
    }

    private var lastReceived = -1L
    private var answered = 0L

    private fun seen() { lastReceived = -1; answered = 0 }

    private fun number(name: String): Long? = try { File(paths.tunnel, "statistics/$name").readText().trim().toLongOrNull() } catch (_: IOException) { null }

    /**
     * The kernel counts handshakes and keepalives among the bytes, so the server last answered when the received bytes
     * last rose. With the block on and the tunnel gone it isn't null: null would take the block away.
     */
    override suspend fun stats(): LinkStats? = withContext(io) {
        val block = blocked()
        val received = if (isUp()) number("rx_bytes") else null
        if (received == null) { seen(); return@withContext if (block) LinkStats(0, 0, 0, blocks = true) else null }
        if (received < lastReceived) seen()
        if (received > 0 && received > lastReceived) answered = now()
        lastReceived = received
        LinkStats(received, number("tx_bytes") ?: 0, answered, blocks = block)
    }

    // MARK: running it

    private suspend fun run(args: List<String>, stdin: String? = null): Ran = one.withLock { start(args, stdin) }

    private suspend fun start(args: List<String>, stdin: String?): Ran = withContext(io) {
        val p = try { ProcessBuilder(pkexec + args).redirectOutput(ProcessBuilder.Redirect.DISCARD).start() } catch (_: IOException) { return@withContext Ran(NO_PKEXEC, "") }
        var said = ""
        val reader = Thread { said = try { p.errorStream.bufferedReader().readText().takeLast(4000) } catch (_: IOException) { "" } }.apply { isDaemon = true; start() }
        // (pkexec reads nothing while it asks: what goes in waits in the pipe)
        try { p.outputStream.use { o -> if (stdin != null) o.write(stdin.toByteArray()) } } catch (_: IOException) {}
        // (the password window can be open for as long as the person takes)
        if (!p.waitFor(15, TimeUnit.MINUTES)) { p.destroy(); return@withContext Ran(BUSY, "") }
        reader.join(2000)
        val lines = said.lines().map { it.trim() }.filter { it.isNotEmpty() }
        Ran(p.exitValue(), (lines.lastOrNull { it.startsWith(PREFIX) } ?: lines.lastOrNull()).orEmpty().removePrefix(PREFIX).take(300))
    }

    private fun noPkexec() = tr("This computer has no pkexec, which VPN Sync needs to connect. Install polkit, then press Connect.")

    /** The helper's exit codes in plain words (its own line is English: shown only as the reason). */
    private fun sentence(r: Ran): String = when (r.code) {
        2 -> tr("The part that connects doesn't understand this version of VPN Sync. Update VPN Sync.")
        10 -> tr("This computer can't use this profile. Get its profile again.")
        12 -> tr("This computer can't block the internet without the VPN. Install nftables, or switch the block off.")
        13 -> when {
            "wireguard-tools" in r.said -> tr("This computer has neither NetworkManager nor wg-quick. Install wireguard-tools, then press Connect.")
            "resolvconf" in r.said -> tr("Install openresolv or systemd-resolved, then press Connect: the VPN's name server needs one of them.")
            "no WireGuard" in r.said -> tr("This computer's system has no WireGuard.")
            else -> tr("Something this computer needs to connect is missing. (%@)", r.said)
        }
        14 -> r.said.substringAfter('(', "").removeSuffix(")").let { if (it.isEmpty()) tr("The VPN didn't come up. Try again.") else tr("The VPN didn't come up. (%@)", it) }
        BUSY -> tr("Another change to the connection is still going on. Try again.")
        NO_PKEXEC -> noPkexec()
        127 -> if (paths.helper.isFile) tr("This computer didn't give permission to connect. An administrator's password may be needed.")
            else tr("The part that connects isn't installed. Press Connect to install it.")
        else -> tr("The connection couldn't be started. (%@)", r.said.ifEmpty { "${r.code}" })
    }

    private companion object {
        const val NAME_NOT_FOUND = 11
        const val BUSY = 15
        const val DISMISSED = 126
        /** Ours: there is no pkexec to start. */
        const val NO_PKEXEC = -1
        const val PREFIX = "vpn-sync-link: "
        const val END = "VPNSYNC_END_OF_FILE"
        const val HELD = "this.linux.held"
        val FILES: List<Pair<String, (LinuxPaths) -> File>> = listOf(
            "vpn-sync-link" to { p -> p.helper },
            "local.vpnsync.link.policy" to { p -> p.policy },
            "vpn-sync-link.service" to { p -> File(p.units, "vpn-sync-link.service") },
            "vpn-sync-link-block.service" to { p -> File(p.units, "vpn-sync-link-block.service") },
            "90-vpn-sync-link" to { p -> p.dispatcher },
        )
    }
}
