package local.vpnsync.link

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import local.vpnsync.model.sentences
import local.vpnsync.tr

/** How a run of vpn-sync-tunnel.exe ended: its exit code, what it printed, and its one line about why not. */
class TunnelRan(val code: Int, val out: String = "", val err: String = "") {
    companion object {
        /** Ours: the program couldn't be started. */
        const val NOT_RUN = -1
        /** Ours: it didn't end in time, so it was ended. What it had done by then only `status` tells. */
        const val NOT_ANSWERED = -2
    }
}

/** What [WindowsLink] needs of Windows: [WindowsTunnel] is the real one, the tests have a made-up one. */
interface TunnelSystem {
    /** Whether this copy of the app carries the program. */
    val present: Boolean
    /** Whether something is installed on this computer. Looked at without running anything. */
    val installed: Boolean
    /** Runs it as the person, with [stdin] on its input, and ends it after [seconds]. Blocks. */
    fun run(args: List<String>, stdin: String?, seconds: Long): TunnelRan
    /** Runs it as an administrator, with Windows' own question: its exit code, or null when the person said no. Blocks. */
    fun elevated(args: List<String>): Int?
    /** The account that runs the app (its SID). */
    fun userSid(): String
}

/** What `status` says (wintunnel/README.md). */
data class TunnelStatus(
    /** "yes", "no", or "other": the installed part isn't the one this copy of the app carries. */
    val installed: String,
    /** Whether this person installed it: nobody else can connect with it. */
    val mine: Boolean = true,
    /** "off", "connecting", "on" or "stopping". */
    val state: String = "off",
    /** "yes", "no", or "pending": it comes or goes, so it isn't to be called blocking. */
    val block: String = "no",
    val start: Boolean = false,
    val peer: String = "",
    /** ms since 1970. */
    val since: Long? = null,
    val received: Long? = null,
    val sent: Long = 0,
) {
    val up: Boolean get() = state != "off"
    /** A block holds, or may. */
    val mayBlock: Boolean get() = block != "no"
    val blocks: Boolean get() = block == "yes"
    /** There is a tunnel, or one is on its way, of this person's. */
    val there: Boolean get() = mine && (up || mayBlock)

    companion object {
        fun parse(said: String): TunnelStatus? {
            val v = said.lineSequence().map { it.trim() }.filter { '=' in it }.associate { it.substringBefore('=') to it.substringAfter('=') }
            return TunnelStatus(
                installed = v["installed"] ?: return null, mine = v["mine"] != "no", state = v["state"] ?: "off", block = v["block"] ?: "no",
                start = v["start"] == "yes", peer = v["peer"].orEmpty(), since = v["since"]?.toLongOrNull()?.times(1000),
                received = v["rx"]?.toLongOrNull(), sent = v["tx"]?.toLongOrNull() ?: 0,
            )
        }
    }
}

/**
 * This computer's tunnel on Windows: a service of its own, installed once with Windows' question, and vpn-sync-tunnel.exe's
 * commands, which the person runs without it (wintunnel/README.md). The profile goes in on stdin, never in an argument or a
 * file. The tunnel and the block outlive this app. What the engine says without waiting ([isUp], [blocked]) is what `status`
 * last said.
 */
class WindowsLink(
    private val system: TunnelSystem,
    /** The app's own program: when it's gone, the service removes itself. null: a copy that wasn't installed. */
    private val appPath: String? = System.getProperty("jpackage.app-path"),
    private val now: () -> Long = System::currentTimeMillis,
    private val io: CoroutineContext = Dispatchers.IO,
    /** For how long [stats] takes what was last read for how it is (each read starts a program). */
    private val freshMs: Long = 1_500,
) : LinkEngine {
    /** (One command at a time, in the order asked. `status` needs no turn.) */
    private val one = Mutex()
    /** Goes up when a command ends: a `status` asked before that says how it was. */
    private var changes = 0
    private var read = Long.MIN_VALUE / 2

    /** What `status` last said; null before the first time. */
    var status: TunnelStatus? by mutableStateOf(null); private set

    /** Asks how it is. null when it can't be told just now; [status] then stays as it was. */
    suspend fun look(): TunnelStatus? {
        // (nothing installed: no program needs to be started to say so)
        if (!system.installed) return TunnelStatus("no").also { status = it }
        val at = changes
        val r = withContext(io) { system.run(listOf("status"), null, STATUS_SECONDS) }
        val s = (if (r.code == 0) TunnelStatus.parse(r.out) else null) ?: return null
        if (at != changes) return status
        status = s; read = now()
        return s
    }

    private suspend fun command(args: List<String>, stdin: String? = null): TunnelRan = one.withLock { inTurn(args, stdin) }

    /** Only with [one] held. */
    private suspend fun inTurn(args: List<String>, stdin: String? = null): TunnelRan {
        val r = withContext(io) { system.run(args, stdin, SECONDS) }
        changes++
        return r
    }

    // MARK: whether it can

    /**
     * The part is there, this person's, and this copy's own. One that is another is good for what is up already: a new one
     * would end that, so it's installed with the next Connect.
     */
    override fun allowed(): Boolean = status.let { it != null && it.mine && (it.installed == "yes" || it.installed == "other" && it.there) }

    /** What the card says before Windows' question, or why there is none to ask; null when nothing is to be said. */
    fun installNote(): String? {
        if (!system.present) return missing()
        val s = status ?: return null
        return when {
            s.installed == "no" -> tr("Windows asks once for permission to install the part that connects.")
            !s.mine -> anotherPersons()
            s.installed == "other" && !s.there -> tr("The part that connects has changed with this version of VPN Sync. Windows asks for permission once more to install the new one.")
            else -> null
        }
    }

    /** Installs the part that connects, with Windows' question, when it isn't there or is another. */
    override suspend fun ask(): Boolean {
        // (a second Connect meanwhile waits for the first, and finds it done)
        one.withLock {
            val s = look() ?: throw failed(if (system.present) noAnswer() else missing())
            if (s.installed != "no" && !s.mine) throw failed(anotherPersons())
            if (s.installed == "yes" || s.installed == "other" && s.there) return true
            if (!system.present) throw failed(missing())
            val code = withContext(io) {
                val args = buildList { add("install"); add("--user"); add(system.userSid()); appPath?.let { add("--app"); add(it) } }
                system.elevated(args)
            }
            changes++
            if (code == null) throw LinkFailed(LinkFailed.Why.Dismissed)
            if (code == TunnelRan.NOT_RUN) throw failed(sentence(code, ""))
            if (code != 0 || look()?.installed != "yes") throw failed(tr("The part that connects couldn't be installed."))
        }
        return true
    }

    /** Takes the part that connects off this computer, with Windows' question. A no leaves it, and that is all right. */
    suspend fun remove() {
        one.withLock {
            val s = look() ?: status ?: return
            if (s.installed == "no" || !s.mine) return
            withContext(io) { system.elevated(listOf("remove")) }
            changes++
        }
        look()
    }

    // MARK: up and down

    override suspend fun up(profile: String, options: LinkOptions) {
        val blocked = status?.blocks == true
        val args = buildList { add("connect"); if (options.block) add("--block"); if (options.atStart) add("--start") }
        val r = command(args, profile)
        seen()
        val read = look()
        if (r.code == 0) return
        // (ended without an answer: what `status` says is there goes, and with the server just asked for that is the new one)
        if (r.code == TunnelRan.NOT_ANSWERED) {
            val there = status?.there == true
            if (there && read != null && serves(profile, read.peer)) return
            throw failed(sentence(r.code, ""), kept = there)
        }
        val said = said(r)
        // (after a new one that didn't come up nothing is there, whether or not `status` can be asked just now)
        if (r.code == 14 && read == null && said.startsWith("the tunnel didn't come up")) status = status?.copy(state = "off", block = "no", start = false)
        when (r.code) {
            // (after these what was up still is)
            10 -> throw failed(tr("This computer can't use this profile. Get its profile again."), kept = true)
            11 -> throw LinkFailed(
                LinkFailed.Why.NoName, kept = true,
                sentence = if (status?.blocks == true) tr("The server's name can't be looked up while the internet is blocked. Press Disconnect, then Connect.") else null,
            )
            12 -> throw failed(tr("This profile doesn't send everything through the VPN, so nothing outside it can be blocked. Switch the block off."), kept = true)
            BUSY -> throw failed(busy(said), kept = true)
            else -> {
                val why = sentence(r.code, said)
                // (it blocked, and now nothing is there: said, or it would be taken for blocked still)
                if (blocked && status?.mayBlock == false) throw failed(sentences(why, tr("The block is off now: until you connect, this computer can use the internet outside the VPN.")))
                // (the service also says 14 for what it refused before it touched anything: what is still there stays)
                throw failed(why, kept = status?.there == true)
            }
        }
    }

    override suspend fun down() {
        val s = look() ?: status ?: return
        // (nothing there, nothing left to connect at the start, or another person's)
        // (one that was there a moment ago may be between two lives, and come back by itself: then it's said all the same)
        if (s.installed == "no" || !s.mine || !(s.up || s.mayBlock || s.start || recently())) return
        val r = command(listOf("disconnect"))
        look()
        val said = said(r)
        if (r.code == 0 || "may connect again" in said) seen()
        if (r.code == 0) return
        throw LinkFailed(
            LinkFailed.Why.Other, tell = true,
            sentence = when {
                r.code == BUSY -> busy(said)
                r.code == TunnelRan.NOT_ANSWERED -> noAnswer()
                "may connect again" in said -> tr("It's disconnected, but it may connect again when this computer starts. Is the disk full?")
                else -> tr("It couldn't be disconnected. (%@)", said.ifEmpty { "${r.code}" })
            },
            // (the tunnel may be gone for all that; one that is between two lives isn't)
            kept = status?.there == true || recently(),
        )
    }

    /** The service connects again by itself after it ended: only Disconnect takes the start and the block away. */
    override suspend fun lost() {}

    override suspend fun startAtBoot(yes: Boolean) {
        // (looked at when it's this one's turn: a `connect` still running has its own word about the start)
        val r = one.withLock {
            val s = look() ?: status ?: return
            if (s.installed == "no" || !s.mine) return
            // (on, the next Connect says it; off, what the service still has to connect with is told)
            if (!(s.there || !yes && s.start)) return
            inTurn(listOf("start", if (yes) "on" else "off"))
        }
        look()
        if (r.code != 0) throw failed(if (r.code == BUSY) busy(said(r)) else sentence(r.code, said(r)))
    }

    /** Whether the service still has something to connect with when the computer starts. */
    fun startsByItself(): Boolean = status.let { it != null && it.mine && it.start }

    // MARK: how it is

    override fun isUp(): Boolean = status.let { it != null && it.mine && it.up }
    override fun blocked(): Boolean = status.let { it != null && it.mine && it.mayBlock }
    override fun probesInside(): Boolean = isUp() || blocked()
    /** Whether there is a tunnel, one on its way, or a block, of this person's. */
    fun there(): Boolean = status?.there == true

    private var lastReceived = -1L
    private var answered = 0L
    private var lastSent = 0L
    /** When it was last seen to be there. */
    private var wasThere = Long.MIN_VALUE / 2

    private fun recently() = now() - wasThere < GONE_MS

    private fun seen() { lastReceived = -1; answered = 0; lastSent = 0; wasThere = Long.MIN_VALUE / 2 }

    /**
     * WireGuard counts handshakes and keepalives among the bytes, so the server last answered when the received bytes last
     * rose. Windows starts a service that ended by itself anew, up to ten seconds later, and meanwhile it says off: only after [GONE_MS] of that it's
     * taken to be gone.
     */
    override suspend fun stats(): LinkStats? {
        val s = if (now() - read in 0 until freshMs) status else look()
        // (it can't be told just now: nothing is promised)
        if (s == null) return LinkStats(lastReceived.coerceAtLeast(0), lastSent, answered)
        if (!s.there) {
            if (s.installed != "no" && recently()) return LinkStats(0, 0, 0, gone = true)
            return null
        }
        wasThere = now()
        val received = s.received
        if (s.state != "on" || received == null) {
            lastReceived = -1; answered = 0
            // (while it connects that is no tunnel that is down)
            return LinkStats(0, 0, 0, blocks = s.blocks, gone = s.state != "connecting")
        }
        if (received < lastReceived) { lastReceived = -1; answered = 0 }
        if (received > 0 && received > lastReceived) answered = now()
        lastReceived = received; lastSent = s.sent
        return LinkStats(received, s.sent, answered, blocks = s.blocks)
    }

    // MARK: words

    private fun failed(sentence: String, kept: Boolean = false) = LinkFailed(LinkFailed.Why.Other, sentence = sentence, kept = kept)
    private fun said(r: TunnelRan): String = r.err.lines().map { it.trim() }.lastOrNull { it.isNotEmpty() }.orEmpty().removePrefix(PREFIX).take(300)
    private fun missing() = tr("This copy of VPN Sync doesn't have the part that connects. Install VPN Sync again.")
    private fun anotherPersons() = tr("Another person on this computer installed the part that connects, so only they can connect here.")
    private fun noAnswer() = tr("The part that connects doesn't answer. Restart this computer and try again.")
    private fun busy(said: String) = if ("doesn't answer" in said) noAnswer()
        else tr("Another change to the connection is still going on. Try again.")

    /** The program's exit codes in plain words (its own line is English: shown only as the reason). */
    private fun sentence(code: Int, said: String): String = when (code) {
        TunnelRan.NOT_ANSWERED -> noAnswer()
        TunnelRan.NOT_RUN -> if (system.present) tr("Windows didn't let the part that connects run. An antivirus program may have stopped it.") else missing()
        2 -> tr("The part that connects doesn't understand this version of VPN Sync. Update VPN Sync.")
        13 -> tr("The part that connects isn't installed. Press Connect to install it.")
        14 -> when {
            "is the disk full" in said -> tr("VPN Sync couldn't save what it needs on this computer. Is the disk full?")
            "switched off in Windows" in said -> tr("The VPN Sync Tunnel service is switched off in Windows. Switch it on in Services, then press Connect.")
            "disconnect first" in said -> tr("The block can't be kept while connecting again. Press Disconnect, then Connect.")
            said == "" || said == "the tunnel didn't come up in time" -> tr("The VPN didn't come up. Try again.")
            else -> tr("The VPN didn't come up. (%@)", said.removePrefix("the tunnel didn't come up (").removeSuffix(")"))
        }
        16 -> anotherPersons()
        else -> tr("The connection couldn't be started. (%@)", said.ifEmpty { "$code" })
    }

    companion object {
        const val SECONDS = 90L
        const val STATUS_SECONDS = 30L
        const val GONE_MS = 20_000L
        private const val BUSY = 15
        private const val PREFIX = "vpn-sync-tunnel: "

        /** Whether [conf] is a profile for the server with this public key, as `status` names it. */
        fun serves(conf: String?, peer: String): Boolean = peer.isNotEmpty() &&
            conf?.lineSequence()?.any { it.substringBefore('=').trim().equals("PublicKey", ignoreCase = true) && it.substringAfter('=').trim() == peer } == true
    }
}
