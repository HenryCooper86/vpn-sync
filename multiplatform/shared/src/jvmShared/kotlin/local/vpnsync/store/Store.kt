package local.vpnsync.store

// The app's state (ios/VPNSyncPhone/Model/Store.swift and the app-level parts of VPNSyncPhoneApp.swift): the saved
// servers (settings in Prefs, private keys in Secrets), one SSH connection per server (reused; through the jump
// server when needed), a live view per server, the app lock, toasts and a few settings.
//
// Everything the screens read is Compose snapshot state, changed on the main thread only (Dispatchers.Main: the
// Android main looper, the Swing thread on the desktop); network and SSH work happens on Dispatchers.IO.

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.File
import java.time.Instant
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlin.coroutines.CoroutineContext
import kotlinx.serialization.builtins.ListSerializer
import local.vpnsync.Strings
import local.vpnsync.cloud.CloudInstance
import local.vpnsync.cloud.CloudTransport
import local.vpnsync.cloud.KtorTransport
import local.vpnsync.model.CommandResult
import local.vpnsync.model.DataAllowance
import local.vpnsync.model.DemoAnswers
import local.vpnsync.model.DemoData
import local.vpnsync.model.NotSent
import local.vpnsync.model.Profiles
import local.vpnsync.model.ReachLog
import local.vpnsync.model.SSHError
import local.vpnsync.model.ServerConfig
import local.vpnsync.model.ServerList
import local.vpnsync.model.ServerPort
import local.vpnsync.model.StoreError
import local.vpnsync.model.reason
import local.vpnsync.model.tooOld
import local.vpnsync.model.toolsTooOld
import local.vpnsync.platform.Platform
import local.vpnsync.platform.Platforms
import local.vpnsync.platform.Prefs
import local.vpnsync.probe.ProbeKeys
import local.vpnsync.probe.ProbeReport
import local.vpnsync.probe.Prober
import local.vpnsync.probe.ServerRank
import local.vpnsync.ssh.Dialer
import local.vpnsync.ssh.OpenSSHKey
import local.vpnsync.ssh.PortMemory
import local.vpnsync.ssh.SSHEndpoint
import local.vpnsync.tr
import local.vpnsync.model.rateUnit as globalRateUnit
import local.vpnsync.model.usageWarnAt as globalWarnAt

/** Paused devices, and devices or people at or past the warning level. */
data class Attention(val paused: Int, val near: Int)

/**
 * @param demo the made-up servers instead of SSH (DemoData, DemoAnswers): no network at all.
 * @param clock now; a test or a picture fixes it (the demo's traffic and usage come from it).
 * @param connector how connections are made; the tests give their own.
 */
class Store(
    val demo: Boolean = false,
    val platform: Platform = Platforms.current,
    internal val connector: Connector = SSHConnector,
    val clock: () -> Instant = { Instant.now() },
    internal val io: CoroutineDispatcher = Dispatchers.IO,
    internal val main: CoroutineDispatcher = Dispatchers.Main,
    /** Each address and port of a dial starts this long after the one before. */
    internal val stagger: Duration = Dialer.stagger,
    cloudTransport: CloudTransport? = null,
    /** This app's version, which is what a release brings ([local.vpnsync.platform.AppInfo.version]; "" when unknown). */
    internal val appVersion: () -> String = { local.vpnsync.platform.AppInfo.version },
) {
    /** The settings; the demo's are its own, in memory, so its made-up servers never touch the real ones. */
    internal val prefs: Prefs = if (demo) local.vpnsync.platform.MemoryPrefs() else platform.prefs
    /** The demo's keys and tokens too: in memory, never the real keyring. */
    internal val keychain = Keychain(if (demo) local.vpnsync.platform.MemorySecrets() else platform.secrets)
    /** The demo's own folder for what would be files (the reach log, downloaded profiles): gone with it (end). */
    private val demoDir: File? by lazy { if (demo) java.nio.file.Files.createTempDirectory("vpnsync-sample").toFile() else null }
    /** The store's own work; ServerLive's loops are jobs in it. */
    internal val scope = CoroutineScope(SupervisorJob() + main)
    internal val transport: CloudTransport by lazy { cloudTransport ?: KtorTransport() }

    // MARK: what the screens read

    var servers: List<ServerConfig> by mutableStateOf(emptyList())
        private set
    private val _live = mutableStateMapOf<String, ServerLive>()
    /** The live view of each saved server, by name. */
    val live: Map<String, ServerLive> get() = _live
    var locked: Boolean by mutableStateOf(false)
        internal set
    /** A .vpnsync file waiting for its passphrase (openImport). */
    var pendingImport: ByteArray? by mutableStateOf(null)
    /** A one-line message at the bottom of the screen ("tv is paused."); show() sets it. */
    var toast: String? by mutableStateOf(null)
    /** Cloud instance state per server (when the import included its key or token). */
    val instances = mutableStateMapOf<String, CloudInstance>()
    /** The plan's data allowance per server, and why it couldn't be read. */
    val allowances = mutableStateMapOf<String, DataAllowance>()
    val allowanceErrors = mutableStateMapOf<String, String>()
    /** The overage guard on each server (vpn-usage guard), what it said when it couldn't be read, and where it's being changed (ServerCare.kt). */
    val guards = mutableStateMapOf<String, local.vpnsync.model.ServerGuard>()
    val guardNotes = mutableStateMapOf<String, String>()
    val guardChanging = androidx.compose.runtime.mutableStateListOf<String>()
    /** The devices whose way through two servers is being changed: kept here, so a sheet closed and opened again knows. */
    val relayChanging = androidx.compose.runtime.mutableStateListOf<String>()
    /** Each server's dynamic DNS name, where a page has read it (ServerCare). */
    internal val ddnsNames = mutableMapOf<String, String>()
    internal val guardLocks = mutableMapOf<String, kotlinx.coroutines.sync.Mutex>()
    /** The setup going on on each server, or one that ended and wasn't seen yet (StoreSetup.kt). */
    val setups = mutableStateMapOf<String, SetupRun>()
    /** Goes up when a key or token is saved or removed (awsKey, hasToken and canPower read it). */
    internal var secretsChanged by mutableIntStateOf(0)

    // settings

    private var _lockEnabled by mutableStateOf(prefs.bool("lockEnabled") ?: !onComputer)
    /** Ask to unlock (biometrics, the screen lock) when the app opens. On a phone until it's turned off; on a computer once it's turned on (ComputerLock.kt). */
    var lockEnabled: Boolean
        get() = _lockEnabled
        set(v) { _lockEnabled = v; prefs.setBool("lockEnabled", v) }

    private var _warnAt by mutableIntStateOf(prefs.int("usageWarnAt") ?: 80)
    /** Early warning at this percentage of a limit (0 = off); the model reads it as usageWarnAt. */
    var warnAt: Int
        get() = _warnAt
        set(v) { _warnAt = v; globalWarnAt = v; prefs.setInt("usageWarnAt", v) }

    private var _rateUnit by mutableStateOf(prefs.string("rateUnit") ?: "bytes")
    /** Speeds in "bytes" (MB/s) or "bits" (Mbit/s). */
    var rateUnit: String
        get() = _rateUnit
        set(v) { _rateUnit = v; globalRateUnit = v; prefs.setString("rateUnit", v) }

    private var _groupByPerson by mutableStateOf(prefs.bool("groupByPerson") ?: false)
    /** The device list grouped by person. */
    var groupByPerson: Boolean
        get() = _groupByPerson
        set(v) { _groupByPerson = v; prefs.setBool("groupByPerson", v) }

    private var _chosenServer by mutableStateOf(prefs.string("chosenServer"))
    /** The server the wide layout shows (kept for the next start); null when it was removed or renamed away. */
    var chosenServer: String?
        get() = _chosenServer?.takeIf { server(it) != null }
        set(v) { _chosenServer = v; prefs.setString("chosenServer", v) }

    /** An import renamed a server: what's kept under its name moves, and the chosen server follows. */
    internal fun moveKept(old: String, new: String) {
        prefs.moveKept(old, new)
        if (_chosenServer == old) _chosenServer = new
    }

    private var _language by mutableStateOf(prefs.string("language")?.let { l -> Strings.Language.entries.firstOrNull { it.name == l } } ?: Strings.Language.System)
    /** System, English or Chinese. */
    var language: Strings.Language
        get() = _language
        set(v) { _language = v; Strings.language = v; prefs.setString("language", v.name) }

    private var _checkNewVersions by mutableStateOf(prefs.bool("checkNewVersions") ?: true)
    /** Ask GitHub once a day whether a newer VPN Sync is out (on until it's turned off; set it with setCheckNewVersions). */
    var checkNewVersions: Boolean
        get() = _checkNewVersions
        internal set(v) { _checkNewVersions = v }
    internal var newestSeen: String? by mutableStateOf(null)
    internal var dismissedVersion: String? by mutableStateOf(null)
    internal var versionLoop: Job? = null
    /** The newest release's number when it is newer than this app and the switch is on, and wasn't dismissed; else null. */
    val newVersion: String? get() {
        val v = newestSeen
        if (!checkNewVersions || demo || v == null || v == dismissedVersion) return null
        return v.takeIf { local.vpnsync.model.VersionCheck.isNewer(it, appVersion()) }
    }
    /** The Update button's work (Update.kt): downloading, checking, installing, or why it stopped; null when none. */
    var updating: Updating? by mutableStateOf(null)
        internal set
    internal var updateJob: Job? = null
    /** The keys an update has to be signed with; only the tests put another one here (with a throwaway key). */
    internal var updateKeys: List<String> = local.vpnsync.model.SignedRelease.trustedKeys
    /** How an update's files are downloaded; only the tests put another one here. */
    internal var downloads: local.vpnsync.cloud.Downloads = local.vpnsync.cloud.HttpsDownloads()

    // MARK: hooks for the platform

    /** Whether a VPN is on (the platform knows; the live view words a timeout differently without one). */
    var vpnOn: () -> Boolean = { false }

    /** This device's own connection, where the app has one (link/ThisDevice.kt); never the sample's. */
    var thisDevice: local.vpnsync.link.ThisDevice? = null

    /**
     * The blocking check's probes. Android binds them to the physical network through Prober.physicalNetwork;
     * the tests put their own here.
     */
    var probe: suspend (host: String, ports: List<ServerPort>, keys: ProbeKeys?) -> ProbeReport =
        { host, ports, keys -> Prober.run(host, ports, keys) }

    // MARK: what isn't shown

    private val connections = mutableStateMapOf<String, ServerConnection>()
    private val connecting = mutableMapOf<String, Deferred<ServerConnection>>()
    internal val stopPolls = mutableMapOf<String, Job>()
    /** The network each connection was opened on. */
    private val openedOn = mutableMapOf<String, String>()
    /** How often this device's own VPN had gone on or off when each connection was begun. */
    private val madeAt = mutableMapOf<String, Int>()
    private val turns: Int get() = thisDevice?.turns ?: 0
    private var network: String? = null
    private var promptOnActive = true
    /** The platform's unlock prompt is up (Android: the system's panel over the lower part of the screen). */
    var unlocking: Boolean by mutableStateOf(false)
        internal set
    /** Why the last unlock didn't (Windows Hello isn't set up), under the lock or in Settings; null after a cancel. */
    var lockProblem: String? by mutableStateOf(null)
        internal set
    internal var lockGeneration = 0
    /** In the background (Android: the activity stopped): nothing's live, and the profiles were deleted. */
    var inBackground: Boolean by mutableStateOf(false)
        private set
    /** How many changes run now ([changing]). Reading and the live views don't count. */
    private var changes = 0
    /** The app isn't in front, or locked: no live view starts, and what a running change still has open closes with its end. */
    internal var quiet = false
        private set
    /** end() was called: no connection is made any more. */
    var ended = false
        private set

    /** Where a device's profiles are downloaded to (cleared at start and in the background: they hold private keys). */
    /** Whose files are in [profilesDir]: the device page that is open. */
    internal var profilesOf: Any? = null
    val profilesDir: File get() = File(demoDir ?: platform.cacheDir, "profiles")

    init {
        globalWarnAt = _warnAt
        globalRateUnit = _rateUnit
        Strings.language = _language
        Profiles.clear(profilesDir)          // what a killed app left
        loadNewVersion()
        if (!demo) clearUpdate()            // (what a killed app downloaded)
        servers = if (demo) demoServers() else stored()
        locked = lockEnabled && servers.isNotEmpty() && !demo && platform.canLock
        for (s in servers) _live[s.name] = ServerLive(s.name, this)
        resumeSetups()
    }

    /** Closes everything: no connection is made any more. */
    fun end() {
        ended = true
        for (l in _live.values) l.stop()
        for (n in connections.keys.toSet() + connecting.keys) disconnect(n)
        scope.cancel()
        if (demo) demoDir?.deleteRecursively()
    }

    // MARK: this device's network

    /**
     * This network's name, as what's remembered about it is kept by. A different one than before means the blocking
     * checks start over.
     */
    suspend fun networkName(): String {
        if (demo) return ""
        val now = try { withContext(io) { platform.networkName() } } catch (e: CancellationException) { throw e } catch (_: Exception) { network ?: "" }
        withContext(main) { noteNetwork(now) }
        return now
    }

    /** The platform saw the network change (Android's connectivity callback, a desktop's interfaces): look again. */
    fun networkChanged() {
        if (demo || ended) return
        scope.launch { networkName() }
    }

    private fun noteNetwork(now: String) {
        if (network == now) return
        val known = network != null
        network = now
        if (known) for (l in _live.values) l.networkChanged()
    }

    // MARK: persistence

    /** The servers as they were saved last. */
    fun stored(): List<ServerConfig> = prefs.get("servers", serverList) ?: emptyList()

    internal fun save() {
        if (demo) return
        prefs.put("servers", serverList, servers)
    }

    internal fun setServers(list: List<ServerConfig>) { servers = list }

    fun server(name: String): ServerConfig? = servers.firstOrNull { it.name == name }

    internal fun addLive(name: String): ServerLive = _live.getOrPut(name) { ServerLive(name, this) }
    internal fun dropLive(name: String) { _live.remove(name)?.stop() }

    /** The blocking checks of the last 7 days for a server (the 24-hour report shows them). */
    fun reachLog(name: String): ReachLog = ReachLog(File(File(demoDir ?: platform.dataDir, "reach"), ReachLog.safeFileName(name) + ".tsv"))

    // MARK: connections

    /**
     * The open connection to a server: through its jump server first when it has one (such servers usually don't
     * answer SSH from outside), then its last known IP, then its configured host; at each of them the normal SSH port,
     * then the second one (the one that worked last on this network first). A host key that doesn't match the pinned
     * one stops right there. Under the lock there is none, except for the steps of a change ([changing]).
     */
    suspend fun connection(name: String): ServerConnection = withContext(main) {
        val step = currentCoroutineContext()[ChangeStep] != null
        if (locked && !step || ended) throw SSHError.Closed
        // (one from before this device's own VPN went on or off leads nowhere any more, though nobody has told it yet)
        if (madeAt[name] != turns) disconnect(name)
        connections[name]?.let { if (it.isActive) return@withContext it }
        val t = connecting[name] ?: startOpening(name)
        val c = opened(t)
        if (locked && !step || ended || !c.isActive) throw SSHError.Closed
        c
    }

    /**
     * One opening per server: who asks meanwhile waits for it. disconnect() gives up on it. It may be a change's as well as
     * a live view's, so it counts as a step itself (for its jump server), and goes on under the lock while a change runs.
     */
    private fun startOpening(name: String): Deferred<ServerConnection> {
        madeAt[name] = turns
        lateinit var t: Deferred<ServerConnection>
        t = scope.async(ChangeStep, start = CoroutineStart.LAZY) {
            try {
                val c = open(name)
                if (locked && changes == 0 || ended || connecting[name] !== t) { c.close(); throw SSHError.Closed }      // disconnected meanwhile
                connections[name] = c
                c
            } finally {
                if (connecting[name] === t) connecting.remove(name)
            }
        }
        connecting[name] = t
        t.start()
        return t
    }

    /** A connection being made; one that was given up on (disconnect) is "closed" for whoever waited for it. */
    private suspend fun opened(t: Deferred<ServerConnection>): ServerConnection =
        try { t.await() } catch (e: CancellationException) {
            currentCoroutineContext().ensureActive()
            throw SSHError.Closed
        }

    /** Closes a server's connection, and gives up on one still being made. */
    fun disconnect(name: String) {
        connections.remove(name)?.close()
        connecting.remove(name)?.cancel()
    }

    private suspend fun open(name: String): ServerConnection {
        val s = server(name) ?: throw StoreError.UnknownServer(name)
        // (off the main thread: a locked desktop keyring may ask to be unlocked first)
        val key = withContext(io) { OpenSSHKey.parse(keychain.key(name) ?: throw StoreError.NoKey(name)) }
        var lastError: Throwable = SSHError.Closed
        val jump = ServerList.jump(name, servers)
        if (jump != null) {
            jumping@ for (again in listOf(false, true)) {
                try {
                    val via = connection(jump.name)
                    try {
                        return dial(s, listOf(jump.ip), PortMemory.ports(s.port, s.altPort, null), key, via)
                    } catch (e: Throwable) {
                        // the jump server's own connection may be what died: then again over a new one
                        if (again || !PortMemory.silence(e) || !currentCoroutineContext().isActive || !isGone(via)) throw e
                        lost(jump.name, via)
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: SSHError) {
                    when (e) {
                        SSHError.HostKeyMismatch, SSHError.AuthFailed, SSHError.BadPinnedKey -> throw e
                        else -> { lastError = e; break@jumping }
                    }
                } catch (e: Throwable) {
                    lastError = e; break@jumping
                }
            }
        }
        val net = networkName()
        val hosts = s.hosts
        if (hosts.isEmpty()) throw lastError
        // a server that has a jump server and didn't answer through it: a shorter wait, so it doesn't stall
        val timeout = if (jump != null) 5.seconds else 12.seconds
        val d = Dialer.direct(hosts, s.port, s.altPort, PortMemory.port(prefs, name, net), stagger,
            connect = { c -> dialOne(s, c.host, c.port, key, null, timeout) }, close = { it.close() })
        openedOn[name] = net
        d.secondPort?.let { noteAltPort(name, it) }
        d.remember?.let { PortMemory.set(prefs, it, name, net) }
        return d.dialed.connection
    }

    private suspend fun dial(s: ServerConfig, hosts: List<String>, ports: List<Int>, key: OpenSSHKey,
                             through: ServerConnection?, timeout: Duration = 12.seconds): ServerConnection =
        Dialer.race(Dialer.candidates(hosts, ports), stagger,
            connect = { c -> dialOne(s, c.host, c.port, key, through, timeout) }, close = { it.close() }).connection

    private suspend fun dialOne(s: ServerConfig, host: String, port: Int, key: OpenSSHKey, through: ServerConnection?,
                                timeout: Duration): ServerConnection {
        currentCoroutineContext().ensureActive()
        return connector.connect(SSHEndpoint(host, port, s.user, key, s.hostKey), through, timeout)
    }

    internal suspend fun isGone(c: ServerConnection): Boolean {
        if (!c.isActive) return true
        return try { c.run("true", timeout = 5.seconds); false } catch (e: CancellationException) { throw e } catch (_: Throwable) { true }
    }

    /**
     * A connection went silent or was cut off. When that's what a network blocking its port looks like, the next one
     * tries the other port first.
     */
    suspend fun lost(name: String, c: ServerConnection): Unit = withContext(main) {
        val via = c.jump
        val j = server(name)?.jump
        if (via != null && j != null) {
            if (isGone(via)) lost(j, via)
        } else if (c.lookedBlocked) {
            val s = server(name)
            val alt = s?.altPort
            if (s != null && alt != null && openedOn[name] == network) {
                PortMemory.set(prefs, if (c.port == alt) s.port else alt, name, network ?: "")
            }
        }
        c.close()
        if (connections[name] === c) connections.remove(name)
    }

    /** The port the open connection to a server uses (not through a jump server). */
    fun portInUse(name: String): Int? = connections[name]?.takeIf { it.isActive && it.jump == null }?.port

    /** The server's second SSH port, as it or a check reported it; null: it has none. */
    fun noteAltPort(name: String, port: Int?) {
        val i = servers.indexOfFirst { it.name == name }
        if (i < 0 || servers[i].altPort == port) return
        servers = servers.toMutableList().also { it[i] = it[i].copy(altPort = port) }
        if (port == null) prefs.remove(PortMemory.key(name))
        save()
    }

    /** The server reported its current public IP: connect there next time. */
    fun noteIP(name: String, ip: String) {
        val i = servers.indexOfFirst { it.name == name }
        if (i < 0 || servers[i].lastIP == ip) return
        servers = servers.toMutableList().also { it[i] = it[i].copy(lastIP = ip) }
        save()
    }

    fun sudo(name: String): String = if (server(name)?.user == "root") "" else "sudo -n "

    // MARK: commands

    /**
     * Runs one of the server tools (as root via sudo unless the login is root). A dropped connection is reopened
     * once, but only while the command hasn't been sent: once it may have run (a timeout, a reboot), running it again
     * would do it twice. `root = false` for what needs no rights (a speed test shouldn't time sudo). Without a connection
     * it fails with NotSent.
     */
    suspend fun run(name: String, command: String, stdin: ByteArray? = null, timeout: Int = 120, root: Boolean = true): CommandResult =
        withContext(main) {
            if (demo) return@withContext DemoAnswers.run(name, command, clock(), stdin)
            val line = if (root) sudo(name) + command else command
            val c = toSend(name)
            try {
                c.run(line, stdin, timeout.seconds)
            } catch (e: NotSent) {
                if (c.isActive) throw e         // refused, not dropped; the live view still uses it
                lost(name, c)
                toSend(name).run(line, stdin, timeout.seconds)
            }
        }

    /** The connection for a command. No connection: the command wasn't sent, which its error says ([local.vpnsync.model.answerLost]). */
    private suspend fun toSend(name: String): ServerConnection =
        try { connection(name) } catch (e: CancellationException) { throw e } catch (e: StoreError) { throw e } catch (e: Exception) { throw NotSent(e) }

    /**
     * After a command whose answer was lost: waits until the server has finished what it's at. Its tools hold this lock
     * while they change something (take_lock in server/lib/common.sh), also when nobody listens any more.
     */
    suspend fun waitForTools(name: String, seconds: Int): Unit = withContext(main) {
        connections[name]?.let { if (isGone(it)) lost(name, it) }
        try { run(name, "flock -w $seconds /run/vpn-sync.lock true", timeout = seconds + 15) } catch (e: CancellationException) { throw e } catch (_: Exception) {}
    }

    /** Runs a tool and turns a non-zero exit into an error with its last lines. */
    suspend fun tool(name: String, command: String, timeout: Int = 120): String {
        val r = run(name, command, timeout = timeout)
        if (r.code < 0) throw SSHError.Closed        // it ended without saying how
        if (r.code != 0) {
            val msg = (if (r.stderr.isEmpty()) r.text else r.stderr).split("\n").takeLast(2).joinToString(" ")
            throw StoreError.Failed(if (msg.isEmpty()) tr("The server said no (exit %lld).", r.code) else msg)
        }
        return r.text
    }

    /** The same for a command that older server tools don't have: it says so then. */
    suspend fun newTool(name: String, tool: String, command: String, args: String = "", timeout: Int = 120, stdin: ByteArray? = null): String {
        val r = run(name, "/usr/local/sbin/$tool " + listOf(command, args).filter { it.isNotEmpty() }.joinToString(" "), stdin = stdin, timeout = timeout)
        if (r.code < 0) throw SSHError.Closed
        if (r.code == 0) return r.text
        throw StoreError.Failed(if (r.tooOld(tool, command)) toolsTooOld(name) else r.reason(tool))
    }

    // MARK: a change that's running

    /**
     * Runs a change of several steps as one that counts. When the app is left or locked meanwhile, the lock comes up at
     * once and the live views stop, but this change's own steps keep their connections and may make new ones: cut off, a
     * server tool stops halfway, or the steps after it are missing (a guest without its last day). With the end of the last
     * change the connections close, unless the app is back and open by then. Reading isn't a change.
     */
    suspend fun <T> changing(what: suspend () -> T): T {
        val job = currentCoroutineContext()[Job]
        return withContext(main + ChangeStep) {
            changes += 1
            job?.let { changing += it }
            try { what() } finally {
                changes -= 1
                job?.let { changing -= it }
                if (changes == 0 && (quiet || locked)) closeConnections()
            }
        }
    }
    private val changing = mutableListOf<Job>()

    /** What isn't done yet isn't: the servers are about to be others, perhaps of the same names (the TV). */
    internal fun stopChanges() { for (j in changing.toList()) j.cancel() }

    /** The same in a job of its own, for a button: what went wrong is said in a toast. */
    internal fun launchChange(what: suspend () -> Unit): Job = scope.launch {
        try { changing(what) } catch (e: CancellationException) { throw e } catch (e: Exception) { show(said(e)) }
    }

    private fun closeConnections() {
        for (n in connections.keys.toSet() + connecting.keys) disconnect(n)
    }

    // MARK: lifecycle and lock

    /** The app is in front (Android onResume, the desktop window at start): unlock if it's locked, go live. */
    fun becameActive() {
        inBackground = false
        quiet = false
        if (locked && promptOnActive) unlock()
        promptOnActive = false
        for (l in _live.values) l.start()
        clearShared()
        toast?.let { clearToast(it) }
        networkChanged()
        keepVersionFresh()
    }

    /** The app went to the background (Android onStop): everything closes (after a change that runs), profiles go, and it locks. */
    fun wentToBackground() {
        inBackground = true
        lockGeneration += 1
        goQuiet()
        promptOnActive = true
        if (lockEnabled && servers.isNotEmpty() && !demo && platform.canLock) locked = true
        Profiles.clear(profilesDir)
        clearShared()
    }

    /**
     * The copies made for a share sheet (some hold keys). A new one may still be being read by the app it went to, so
     * only those ten minutes old or more go.
     */
    private fun clearShared(now: Long = System.currentTimeMillis()) {
        platform.sharedDir?.listFiles()?.filter { now - it.lastModified() >= 600_000 }?.forEach { it.delete() }
    }

    /**
     * The app is behind a screen of the system's that answers it (a file picker, a save screen, the unlock prompt):
     * none of those needs a server, so the live views stop and the connections close (after a change that runs), but
     * nothing locks and the profiles stay (a save screen is saving one). [becameActive] starts it all again.
     */
    fun behindSystemScreen() = goQuiet()

    internal fun goQuiet() {
        quiet = true
        for (t in stopPolls.values) t.cancel()
        stopPolls.clear()
        for (l in _live.values) l.stop()
        if (changes == 0) closeConnections()
    }

    /** Asks the platform to unlock (biometrics, the screen lock); goes live when it did. */
    fun unlock() {
        if (demo) { locked = false; return }
        if (unlocking) return
        if (!platform.canLock) { unlocked(); return }       // nothing to unlock with
        val gen = lockGeneration
        unlocking = true
        scope.launch {
            val ok = try { platform.unlock(tr("Unlock your servers")) } catch (e: CancellationException) { throw e } catch (_: Exception) { false }
            unlocking = false
            if (!ok && lockGeneration == gen) lockProblem = platform.unlockProblem
            if (!ok || lockGeneration != gen || inBackground) return@launch
            unlocked()
        }
    }

    private fun unlocked() {
        locked = false
        quiet = false
        lockProblem = null
        for (l in _live.values) l.start()
        toast?.let { clearToast(it) }
    }

    /** A one-line message at the bottom of the screen, long enough to read: what a change says while the app is away waits for its return. */
    fun show(message: String) {
        toast = message
        clearToast(message)
    }

    private var toastClock: Job? = null

    private fun clearToast(message: String) {
        val seconds = maxOf(3.5, message.length / 18.0)
        toastClock?.cancel()
        toastClock = scope.launch {
            delay((seconds * 1000).toLong())
            if (toast == message && !inBackground && !locked) toast = null
        }
    }

    // MARK: everything at once

    val onlineEverywhere: Int get() = _live.values.sumOf { it.onlineNames.size }
    val limitAttention: Attention get() = _live.values.fold(Attention(0, 0)) { a, l ->
        val x = l.limitAttention
        Attention(a.paused + x.paused, a.near + x.near)
    }
    /** All servers' speeds together, bytes/s. */
    val totalDown: Double get() = _live.values.sumOf { l -> l.rates.values.sumOf { it.down } }
    val totalUp: Double get() = _live.values.sumOf { l -> l.rates.values.sumOf { it.up } }

    /** The servers by how well they answer from here (their last blocking checks). */
    val ranked: List<ServerRank> get() = ServerRank.rank(servers.map { Pair(it.name, _live[it.name]?.reach) })
    /** "Best right now": the first that answers with a VPN open, else the first that answers. */
    val bestServer: ServerRank? get() = ranked.let { r -> r.firstOrNull { it.reachable && it.openVPNs > 0 } ?: r.firstOrNull { it.reachable } }

    /** Best Server Now: every server's blocking check at once. */
    suspend fun probeAll() = coroutineScope {
        servers.mapNotNull { _live[it.name] }.map { l -> async { l.checkReach() } }.awaitAll()
        Unit
    }

    /** Pull to refresh: every live view starts over. */
    fun restartAll() { for (l in _live.values) l.restart() }

    internal fun demoServers(): List<ServerConfig> = DemoData.servers.map {
        ServerConfig(it.name, it.ip, "ubuntu", 22, it.jump, if (it.jump == null) null else "172.31.0.20", it.ip, "")
    }
}

/** In the context of a change's steps ([Store.changing]): they get a connection under the lock too. */
private object ChangeStep : CoroutineContext.Element, CoroutineContext.Key<ChangeStep> {
    override val key: CoroutineContext.Key<*> get() = this
}

private val serverList = ListSerializer(ServerConfig.serializer())

/** What an error says, as Swift's localizedDescription does. */
internal fun said(e: Throwable): String = e.message?.takeIf { it.isNotEmpty() } ?: e.javaClass.simpleName
