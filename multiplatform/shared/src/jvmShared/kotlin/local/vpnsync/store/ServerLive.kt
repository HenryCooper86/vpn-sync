package local.vpnsync.store

// One server, live (ios/VPNSyncPhone/Model/ServerLive.swift): a `vpn-status --watch 3` stream over SSH while the app
// is open, turned into who's online on which VPN, speeds, services, usage and limits, and an activity log; and what
// the server's page asks of it (Check Profiles, the blocking check, the speed test, devices, pause and remove).

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.time.Instant
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.vpnsync.link.LinkState
import local.vpnsync.model.NotSent
import local.vpnsync.model.answerLost
import local.vpnsync.model.notDone
import local.vpnsync.model.AddonInfo
import local.vpnsync.model.DayTraffic
import local.vpnsync.model.DemoData
import local.vpnsync.model.DevInfo
import local.vpnsync.model.DeviceInfo
import local.vpnsync.model.DeviceKind
import local.vpnsync.model.HealthPoint
import local.vpnsync.model.LinkQualityPoint
import local.vpnsync.model.LiveEvent
import local.vpnsync.model.LiveState
import local.vpnsync.model.NetCounters
import local.vpnsync.model.OVPNConn
import local.vpnsync.model.ProfileCheck
import local.vpnsync.model.Rate
import local.vpnsync.model.SSHError
import local.vpnsync.model.SSHPort
import local.vpnsync.model.SetupCommand
import local.vpnsync.model.ServerHealth
import local.vpnsync.model.ServerPort
import local.vpnsync.model.ServerSnapshot
import local.vpnsync.model.ServerTotals
import local.vpnsync.model.ServerUpkeep
import local.vpnsync.model.ServiceState
import local.vpnsync.model.SnapshotParser
import local.vpnsync.model.StoreError
import local.vpnsync.model.TrafficPoint
import local.vpnsync.model.UsageEvent
import local.vpnsync.model.UsageHistory
import local.vpnsync.model.UsageState
import local.vpnsync.model.WGPeer
import local.vpnsync.model.addressWithPort
import local.vpnsync.model.joinNames
import local.vpnsync.model.plusSeconds
import local.vpnsync.model.secondsSince
import local.vpnsync.model.shellQuoted
import local.vpnsync.model.text
import local.vpnsync.model.usageWarnFraction
import local.vpnsync.link.KeysChange
import local.vpnsync.link.changingKeys
import local.vpnsync.platform.Prefs
import local.vpnsync.probe.PortProbe
import local.vpnsync.probe.ProbeKeys
import local.vpnsync.probe.ProbeReport
import local.vpnsync.probe.ProbeResult
import local.vpnsync.tr

class ServerLive internal constructor(val name: String, private val store: Store) {
    sealed class Link {
        object Off : Link()
        object Connecting : Link()
        object Live : Link()
        data class Retrying(val why: String) : Link()
    }

    val id: String get() = name

    var link: Link by mutableStateOf(Link.Off)
        private set
    /** Connections, speeds and services (the same logic as the Mac's). */
    private var state by mutableStateOf(LiveState())
    val lastSnapshot: Instant? get() = state.lastSnapshot
    val services: Map<String, ServiceState> get() = state.services
    val ovpn: Map<String, OVPNConn> get() = state.ovpn
    val wg: Map<String, WGPeer> get() = state.wg
    val rates: Map<String, Rate> get() = state.rates
    /** All devices, the last 15 minutes. */
    var history: List<TrafficPoint> by mutableStateOf(emptyList()); private set
    /** Per device, the last 15 minutes. */
    var deviceHistory: Map<String, List<TrafficPoint>> by mutableStateOf(emptyMap()); private set
    /** CPU, memory and load, the last 15 minutes. */
    var healthHistory: List<HealthPoint> by mutableStateOf(emptyList()); private set
    /** TCP retransmits, the last 15 minutes. */
    var linkQualityHistory: List<LinkQualityPoint> by mutableStateOf(emptyList()); private set
    private var prevNetCounters: NetCounters? = null
    /** Connects and disconnects while the app is open, newest first. */
    var events: List<LiveEvent> by mutableStateOf(emptyList()); private set
    var usage: UsageState? by mutableStateOf(null); private set
    /** Limit events while the app is open, newest first. */
    var usageEvents: List<UsageEvent> by mutableStateOf(emptyList()); private set
    var totals: ServerTotals? by mutableStateOf(null); private set
    var days: List<DayTraffic> by mutableStateOf(emptyList()); private set
    /** What an OpenVPN client said about itself (platform, app), by device. */
    var devInfo: Map<String, DevInfo> by mutableStateOf(emptyMap()); private set
    var devices: List<DeviceInfo> by mutableStateOf(emptyList()); private set
    /** What the server listens on (PORT lines, every ~30 s). */
    var ports: List<ServerPort> by mutableStateOf(emptyList()); private set
    /** Add-ons (extra VPNs and services) and the server's CPU, memory and disk. */
    var addons: List<AddonInfo> by mutableStateOf(emptyList()); private set
    var health: ServerHealth? by mutableStateOf(null); private set
    /** Restart needed, security updates, newer versions (UPKEEP lines, every ~5 min). */
    var upkeep: ServerUpkeep? by mutableStateOf(null); private set
    /** The server answered, but VPN Sync's tools aren't on it (never set up, or taken off): Set Up This Server is what it needs. */
    var toolsMissing: Boolean by mutableStateOf(false); private set
    /** When the stream last said them (System.nanoTime(); the card shows its own reading when that came after). */
    var upkeepTime: Long? = null; private set

    private var task: Job? = null
    private var parser = SnapshotParser()
    private var instanceAsked = Instant.EPOCH
    private var altAsked = false
    private val prefs: Prefs get() = store.prefs

    init {
        if (!store.demo) {
            val cached = prefs.get("devices.$name", Kept.strings) ?: emptyList()
            if (cached.isNotEmpty()) devices = cached.map { DeviceInfo(it) }
            val saved = cachedPorts(prefs, name)
            if (saved.isNotEmpty()) ports = saved
        }
    }

    companion object {
        /** The ports the server reported last time (kept for a stop while it doesn't answer). */
        fun cachedPorts(prefs: Prefs, name: String): List<ServerPort> =
            (prefs.get("ports.$name", Kept.strings) ?: emptyList()).mapNotNull { l ->
                val f = l.split(" ")
                if (f.size != 3) return@mapNotNull null
                val parts = f[2].split("-")
                val a = parts.getOrNull(0)?.toIntOrNull()
                val b = parts.getOrNull(1)?.toIntOrNull()
                if (parts.size == 2 && a != null && b != null && a <= b) return@mapNotNull ServerPort(f[0], f[1], a, if (b > a) b else null)
                f[2].toIntOrNull()?.let { ServerPort(f[0], f[1], it) }
            }
    }

    // MARK: derived

    fun wgOnline(n: String): Boolean = state.wgOnline(n)
    val onlineNames: Set<String> get() = state.onlineNames
    fun isOnline(n: String): Boolean = state.isOnline(n)

    /** Every device: its profiles, anyone connected, anyone with usage or a limit. */
    val allDevices: List<DeviceInfo> get() = DeviceInfo.all(devices, onlineNames, usage)

    fun kind(n: String): DeviceKind = DeviceKind.of(n, devInfo[n]?.platform)

    /** What to call a device: its label, else its name. */
    fun title(n: String): String = usage?.title(n) ?: n

    /** "WireGuard from 203.0.113.5", "OpenVPN and WireGuard from …", or null when offline. */
    fun via(n: String): String? {
        val vpns = mutableListOf<String>()
        if (ovpn[n] != null) vpns += "OpenVPN"
        if (wgOnline(n)) vpns += "WireGuard"
        if (vpns.isEmpty()) return null
        val from = ovpn[n]?.let { addressWithPort(it.realIP, it.port) }
            ?: wg[n]?.endpoint?.let { addressWithPort(it, wg[n]?.port) }
        val names = joinNames(vpns)
        return from?.let { tr("%@ from %@", names, it) } ?: names
    }

    /** One VPN a device is connected on now: the server's port, the device's address and port, its VPN address. */
    data class Connection(val vpn: String, val server: String?, val from: String, val vpnIP: String?)

    /** Each VPN a device is connected on now. */
    fun connections(n: String): List<Connection> {
        val out = mutableListOf<Connection>()
        fun from(ip: String?, port: Int?): String = if (ip == null || ip == "-") tr("unknown address") else addressWithPort(ip, port)
        ovpn[n]?.let { o -> out += Connection("OpenVPN", ports.text("openvpn"), from(o.realIP, o.port), o.vpnIP.ifEmpty { null }) }
        val w = wg[n]
        if (wgOnline(n) && w != null) out += Connection("WireGuard", ports.text("wireguard"), from(w.endpoint, w.port), w.vpnIP)
        return out
    }

    /** When a device was last seen, for offline devices. */
    fun lastSeen(n: String): Instant? {
        val e = events.firstOrNull { it.device == n && !it.connected }?.time
        val hs = wg[n]?.handshake
        return listOfNotNull(e, hs).maxOrNull()
    }

    val limitAttention: Attention get() = usage?.limitAttention(usageWarnFraction)?.let { Attention(it.first, it.second) } ?: Attention(0, 0)

    /** The VPNs this server has (installed, running or not): OpenVPN, WireGuard, Reality, then the add-ons. */
    val vpns: List<Pair<String, String>> get() =
        (listOf("openvpn" to "OpenVPN", "wireguard" to "WireGuard", "reality" to "Reality") + addons.filter { it.isVPN }.map { it.id to it.name })
            .filter { v -> services[v.first]?.let { it.state != "missing" } ?: false }

    // MARK: running

    fun start() {
        if (task != null || store.locked || store.quiet || store.ended) return
        state = state.copy().also { it.newBaseline() }
        // the device may be on another network now
        network += 1; reach = null; recheck += 1
        task = store.scope.launch { loop() }
    }

    fun stop() {
        task?.cancel(); task = null
        devicesTask?.cancel()
        confirmTask?.cancel(); settleTask?.cancel()
        if (link != Link.Off) link = Link.Off
    }

    fun restart() { stop(); start() }

    private suspend fun loop() {
        if (store.demo) { demoLoop(); return }
        var wait = 2L
        altAsked = false
        while (currentCoroutineContext().isActive) {
            link = Link.Connecting
            var open: ServerConnection? = null
            try {
                val conn = store.connection(name)
                open = conn
                // the device list comes alongside the live stream, not before it
                if (!currentCoroutineContext().isActive) return
                devicesTask = store.scope.launch { refreshDevices() }
                parser = SnapshotParser()
                // a line every 3 seconds; its device scan may wait 20 for another one, but the server itself answers meanwhile
                conn.lines(store.sudo(name) + "/usr/local/sbin/vpn-status --watch 3", idle = 25.seconds, ask = 9.seconds)
                    .flowOn(store.io)
                    .collect { line -> parser.feed(line)?.let { apply(it); wait = 2 } }
                if (!currentCoroutineContext().isActive) return
                link = Link.Retrying(tr("The live view stopped."))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                if (!currentCoroutineContext().isActive) return
                toolsMissing = SetupCommand.missingTools(e) && (e.message ?: "").contains("vpn-status")
                // (a timeout here is a stream that went silent)
                // (this device's own VPN isn't answering, and everything of this app's goes into it)
                link = if (store.thisDevice?.link == LinkState.NoAnswer)
                    Link.Retrying(if (store.platform.os == "android") tr("Not reached: this phone's VPN isn't answering.") else tr("Not reached: this computer's VPN isn't answering."))
                else if (e === SSHError.Timeout && !store.vpnOn() && store.server(name)?.altPort == null)
                    Link.Retrying(tr("Port 22 timed out — turn on VPN or enable 2nd SSH port."))
                else Link.Retrying(said(e))
                if (open != null && (!open.isActive || open.lookedBlocked)) {
                    store.lost(name, open)          // the next one may use the other SSH port
                    if (!currentCoroutineContext().isActive) return
                }
                // stopped at its provider, or back with a new IP (taken from the provider)?
                val ipBefore = store.server(name)?.lastIP
                val i = store.refreshInstance(name)
                if (i != null && currentCoroutineContext().isActive) {
                    if (i.isDown) {
                        link = Link.Retrying(tr("The server is %@.", i.label))
                        wait = 30
                    } else if (i.isRunning && store.server(name)?.lastIP != ipBefore) {
                        // the provider reported a new IP: connect again right away
                        wait = 2
                        continue
                    }
                }
            }
            delay(wait.seconds)
            wait = minOf(wait * 2, 30)
        }
    }

    /** Demo: a snapshot from DemoData every 3 seconds, like vpn-status --watch 3. */
    private suspend fun demoLoop() {
        link = Link.Connecting
        refreshDevices()
        var n = 0
        while (currentCoroutineContext().isActive) {
            val p = SnapshotParser()
            for (line in DemoData.snapshot(name, store.clock(), full = n % 10 == 0)) p.feed(line)?.let { apply(it) }
            n += 1
            delay(3.seconds)
        }
    }

    // MARK: check (like the Mac's Check: what changed, without changing anything)

    data class CheckResult(
        val time: Instant,
        val ip: String? = null,
        /** With dynamic DNS on: the name the profiles have instead of the IP. */
        val host: String? = null,
        /** With IPv6 on: the server's IPv6 address. */
        val ipv6: String? = null,
        /** Profiles on the server that still use an old address (0 = up to date). */
        val staleFiles: Int = 0,
        val firstCheck: Boolean = false,
        val added: List<String> = emptyList(),
        val removed: List<String> = emptyList(),
        val updated: List<ProfileCheck.UpdatedDevice> = emptyList(),
    ) {
        val changed: Boolean get() = staleFiles > 0 || added.isNotEmpty() || removed.isNotEmpty() || updated.isNotEmpty()
    }

    // MARK: reachability from this network (the probes)

    var reach: ProbeReport? by mutableStateOf(null); private set
    var reaching: Boolean by mutableStateOf(false); private set
    /** The last check didn't run: it would have gone through this computer's own VPN. */
    var reachThroughVpn: Boolean by mutableStateOf(false); private set
    private var probeKeys: ProbeKeys? = null       // null: fetched at the next check
    /** Counts the networks (and pauses) so far: a check begun on another one isn't shown or recorded. */
    private var network = 0
    /** Goes up when an open server's ports should be checked again. */
    var recheck: Int by mutableIntStateOf(0); private set
    private var askIP = false
    private var confirmTask: Job? = null
    private var settleTask: Job? = null
    private var devicesTask: Job? = null

    /** Another network: forgets what the last one let through and checks again once it has settled. */
    fun networkChanged() {
        network += 1; reach = null
        confirmTask?.cancel(); settleTask?.cancel()
        settleTask = store.scope.launch {
            delay(4.seconds)
            recheck += 1
        }
    }

    /** The server's public IP now: what it or its provider last reported, asked again after a check that nothing answered. */
    private suspend fun reachHost(): String? {
        val s = store.server(name) ?: return null
        val last = s.lastIP
        if (last != null && !(askIP && link == Link.Live)) return last
        val out = try { store.tool(name, "/usr/local/sbin/vpn-endpoint-sync --dry-run", timeout = 60) } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
        val l = out?.split("\n")?.firstOrNull { it.startsWith("ENDPOINT=") }
        if (l != null) {
            val ip = l.drop(9)
            askIP = false
            store.noteIP(name, ip)
            return ip
        }
        return s.lastIP ?: if (s.jump == null) s.host else null
    }

    /**
     * Sends a real handshake to each VPN port over Wi-Fi or cellular (not through a connected VPN). A VPN that stays
     * silent is checked once more after 30 seconds: one lost packet isn't blocking, and the record counts a port as
     * blocked from the second check on.
     */
    suspend fun checkReach(confirm: Boolean = true): Unit = withContext(store.main) {
        if (store.locked || reaching) return@withContext
        // (a result would say how the ports are from the server itself, and go on record as this network's)
        reachThroughVpn = !store.demo && store.thisDevice?.probesInside() == true
        if (reachThroughVpn) { confirmTask?.cancel(); reach = null; return@withContext }
        reaching = true
        try {
            if (store.demo) {
                delay(700.milliseconds)
                // (each made-up server as far away as its city)
                val ms = when (name) { "Tokyo" -> 92; "Frankfurt" -> 168; "Oregon" -> 131; else -> 120 }
                reach = ProbeReport(listOf(
                    PortProbe("openvpn", "tcp", 443, ProbeResult.Answered(ms)),
                    PortProbe("wireguard", "udp", 51820, ProbeResult.NoAnswer),
                    PortProbe("reality", "tcp", 8443, ProbeResult.Answered(ms + 4))), tr("Wi-Fi"), store.clock())
                return@withContext
            }
            var r: ProbeReport
            var from: Int
            do {
                from = network
                // this app's own probe peer; older tools ignore the argument and give the Mac's
                if (probeKeys == null) probeKeys = try { ProbeKeys.parse(store.tool(name, "/usr/local/sbin/vpn-probe-info iphone", timeout = 30)) } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
                val host = reachHost() ?: return@withContext
                val list = ports.ifEmpty { cachedPorts(prefs, name) }
                    .filterNot { it.vpn == "ssh2" || it.silent || (it.vpn == "ssh" && store.server(name)?.jump != null) }
                if (list.isEmpty() || store.locked) return@withContext
                val keys = probeKeys
                r = withContext(store.io) { store.probe(host, list, keys) }
                // (connected while it ran: some went through the VPN)
                if (store.thisDevice?.probesInside() == true) { reachThroughVpn = true; reach = null; return@withContext }
            } while (from != network)
            reach = r
            val report = r
            withContext(store.io) { store.reachLog(name).append(report) { notRunning(it) } }     // for the 24-hour report
            val silent = r.silent.any { !notRunning(it.vpn) }
            if (silent || !r.anyAnswered) probeKeys = null            // the server may have new ones
            if (!r.anyAnswered) askIP = true
            if (silent && confirm) {
                confirmTask?.cancel()
                confirmTask = store.scope.launch {
                    delay(30.seconds)
                    checkReach(confirm = false)
                }
            }
        } finally {
            reaching = false
        }
    }

    // MARK: speed test (over SSH: latency, then 10 MB down and 5 MB up)

    data class Speed(val rtt: Int, val down: Double, val up: Double, val time: Instant)
    var speed: Speed? by mutableStateOf(null); private set
    var speedRunning: Boolean by mutableStateOf(false); private set
    var speedError: String? by mutableStateOf(null); private set

    suspend fun runSpeed(): Unit = withContext(store.main) {
        if (speedRunning) return@withContext
        speedRunning = true; speedError = null
        try {
            if (store.demo) {
                delay(1500.milliseconds)
                speed = Speed(84, 11_400_000.0, 4_100_000.0, store.clock())
                return@withContext
            }
            var best = Int.MAX_VALUE
            for (i in 0 until 3) {
                val t0 = System.nanoTime()
                val ping = store.run(name, "true", timeout = 20, root = false)
                if (ping.code != 0) throw if (ping.code < 0) SSHError.Closed else StoreError.Failed(tr("Speed test failed."))
                best = minOf(best, ((System.nanoTime() - t0) / 1_000_000).toInt())
            }
            val rtt = best / 1000.0
            val down = 10_000_000
            val up = 5_000_000
            var t0 = System.nanoTime()
            val r = store.run(name, "head -c $down /dev/zero", timeout = 120, root = false)
            if (r.code != 0 || r.stdout.isEmpty()) throw if (r.code < 0) SSHError.Closed else StoreError.Failed(tr("Download test failed."))
            val dSecs = maxOf((System.nanoTime() - t0) / 1e9 - rtt, 0.001)
            t0 = System.nanoTime()
            val ur = store.run(name, "cat > /dev/null", stdin = ByteArray(up), timeout = 120, root = false)
            if (ur.code != 0) throw if (ur.code < 0) SSHError.Closed else StoreError.Failed(tr("Upload test failed."))
            val uSecs = maxOf((System.nanoTime() - t0) / 1e9 - rtt, 0.001)
            speed = Speed(best, r.stdout.size / dSecs, up / uSecs, store.clock())
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            speedError = said(e)
        } finally {
            speedRunning = false
        }
    }

    /** A VPN that isn't running doesn't count as blocked. */
    fun notRunning(vpn: String): Boolean = services[vpn]?.let { it.state != "active" } ?: false

    var lastCheck: CheckResult? by mutableStateOf(null)
    var checking: Boolean by mutableStateOf(false)
    var checkError: String? by mutableStateOf(null)

    private val hashKey: String get() = "profileHashes.$name"

    /**
     * Asks the server whether its profiles use its current IP, and compares each device's profile fingerprints with
     * the last check: added, removed and changed devices. Remembers this check.
     */
    suspend fun check(): Unit = withContext(store.main) {
        checking = true; checkError = null
        try {
            val out = store.tool(name, "/usr/local/sbin/vpn-endpoint-sync --dry-run", timeout = 60)
            val e = ProfileCheck.endpoint(out)
            e.ip?.let { store.noteIP(name, it) }
            // fingerprints now: device → VPN → hash
            val now = ProfileCheck.hashes(store.tool(name, "/usr/local/sbin/vpn-export-profiles --hashes", timeout = 30))
            val before = prefs.get(hashKey, Kept.hashes)
            val r = if (before != null) {
                val c = ProfileCheck.changes(before, now)
                CheckResult(store.clock(), e.ip, e.host, e.ipv6, e.stale, false, c.added, c.removed, c.updated)
            } else CheckResult(store.clock(), e.ip, e.host, e.ipv6, e.stale, firstCheck = true)
            prefs.put(hashKey, Kept.hashes, now)
            lastCheck = r
            if (r.added.isNotEmpty() || r.removed.isNotEmpty()) refreshDevices()
        } finally {
            checking = false
        }
    }

    /** The server rewrites its profiles for its current IP (the server half of the Mac's Sync). */
    suspend fun updateProfiles() {
        store.tool(name, "/usr/local/sbin/vpn-endpoint-sync", timeout = 180)
        check()
    }

    /** The device list (profiles on the server). false: it couldn't be read. */
    suspend fun refreshDevices(): Boolean = withContext(store.main) {
        val out = try { store.tool(name, "/usr/local/sbin/vpn-export-profiles --list", timeout = 30) } catch (e: CancellationException) { throw e } catch (_: Exception) { return@withContext false }
        devices = DeviceInfo.parse(out)
        if (!store.demo) prefs.put("devices.$name", Kept.strings, devices.map { it.name })
        true
    }

    /** The usage report right now (after a limit or pause change). false: it couldn't be read. */
    suspend fun refreshUsage(): Boolean = withContext(store.main) {
        val out = try { store.tool(name, "/usr/local/sbin/vpn-usage report", timeout = 30) } catch (e: CancellationException) { throw e } catch (_: Exception) { return@withContext false }
        val u = UsageState.parse(out) ?: return@withContext false
        takeUsage(u)
        true
    }

    // MARK: trends

    /** What vpn-usage history said about some devices (none: all), and when. */
    class TrendRead(val history: UsageHistory? = null, val error: String? = null, val time: Instant = Instant.now()) {
        /** A server that said no is asked again after a minute; an answer is kept for ten. */
        fun isFresh(now: Instant): Boolean = now.secondsSince(time) < (if (error == null) 600 else 60)
    }

    /** By the devices they are of, sorted. */
    var trends: Map<List<String>, TrendRead> by mutableStateOf(emptyMap()); private set

    /** Every day the server has kept, of these devices together. Kept for ten minutes. */
    suspend fun readTrends(devices: List<String>): Unit = withContext(store.main) {
        if (trends[devices]?.isFresh(store.clock()) == true) return@withContext
        try {
            val out = store.newTool(name, "vpn-usage", "history", devices.joinToString(" ") { shellQuoted(it) }, timeout = 60)
            val h = UsageHistory.parse(out)
            trends = trends + (devices to TrendRead(h, if (h == null) tr("The server's answer couldn't be read.") else null, store.clock()))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (e is StoreError) trends = trends + (devices to TrendRead(error = said(e), time = store.clock()))
            // cut off: said, but not kept, and an older reading stays
            else if (trends[devices]?.history == null) trends = trends + (devices to TrendRead(error = said(e), time = Instant.EPOCH))
        }
    }

    // MARK: what the device list and a device's page both do; the result is a toast

    suspend fun setPaused(device: String, on: Boolean) {
        try {
            store.newTool(name, "vpn-usage", if (on) "pause" else "resume", shellQuoted(device))
            refreshUsage()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // with its answer lost it may be done all the same: what the server has once it's done with it says so
            var done = false
            if (answerLost(e)) {
                store.waitForTools(name, 60)
                done = refreshUsage() && (usage?.paused?.get(device) != null) == on
            }
            if (!done) { store.show(notDone(e)); return }
        }
        store.show(if (on) tr("%@ is paused: connected, but no internet.", title(device)) else tr("%@ is back online.", title(device)))
    }

    /**
     * Removes devices; true when all are gone. What's left is read again either way: some may have been removed before
     * a failure, with their usage and limits. With the answer lost, that reading says whether it was done. A command that
     * never went out did nothing: said at once, as the server can't be asked anything more either.
     */
    suspend fun remove(names: List<String>): Boolean {
        var all = false
        // (this device may be one of them, and on that VPN)
        store.changingKeys(name, names, removes = true) {
            var failure: String? = null
            var lost = false
            try { store.tool(name, "/usr/local/sbin/vpn-remove-client ${names.joinToString(" ") { shellQuoted(it) }}", timeout = 140 + 40 * names.size) }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                if (e is NotSent) { store.show(notDone(e)); return@changingKeys KeysChange.NotDone }
                failure = said(e)
                // (with its answer lost it may still be at it)
                lost = answerLost(e)
                if (lost) store.waitForTools(name, 120)
            }
            // whatever became of it, some may be gone: where those went on to another server
            val left = store.followRelayed(name, names, rekey = false)
            val read = refreshDevices()
            refreshUsage()
            if (lost && read && devices.none { it.name in names }) failure = null
            val done = failure ?: if (names.size == 1) tr("Removed %@. Sync on the Mac to update its Desktop folder.", names[0])
                                  else tr("Removed %lld devices.", names.size)
            store.show(listOfNotNull(done, left).joinToString(" "))
            all = failure == null
            // (of several, this device may be gone though not all are)
            val here = store.thisDevice?.entry(name)?.device
            if (all || read && devices.none { it.name == here }) KeysChange.Done else KeysChange.Unsure
        }
        return all
    }

    private fun takeUsage(u: UsageState) {
        val old = usage
        if (old != null && old != u) {
            val new = UsageEvent.changes(old, u)
            if (new.isNotEmpty()) usageEvents = (new.reversed() + usageEvents).take(200)
        }
        if (!store.demo && usage?.labels != u.labels) prefs.put("labels.$name", Kept.stringMap, u.labels)
        usage = u
    }

    /**
     * The second SSH port is used when the normal one doesn't get through. It's forgotten when the server itself says
     * it's off, not for a list without it.
     */
    private fun noteSecondPort(ports: List<ServerPort>) {
        val p = ports.firstOrNull { it.vpn == "ssh2" }?.port
        if (p != null) {
            store.noteAltPort(name, p); altAsked = false
        } else if (store.server(name)?.altPort != null && !altAsked) {
            altAsked = true
            store.scope.launch {
                val r = try { store.run(name, "/usr/local/sbin/vpn-ssh-port status", timeout = 30) } catch (e: CancellationException) { throw e } catch (_: Exception) { return@launch }
                if (r.code != 0) return@launch
                val on = SSHPort.parse(r.text) ?: return@launch
                store.noteAltPort(name, on.port)
            }
        }
    }

    private fun addEvent(e: LiveEvent) {
        events = (listOf(e) + events).take(300)
    }

    internal fun apply(s: ServerSnapshot) {
        val now = s.time
        link = Link.Live
        toolsMissing = false
        // it's up, whatever the provider last said ("stopped" stays on screen otherwise)
        val inst = store.instances[name]
        if (inst != null && !inst.isRunning && now.secondsSince(instanceAsked) > 15) {
            instanceAsked = now
            store.scope.launch { store.refreshInstance(name) }
        }
        if (s.addons != addons) addons = s.addons
        val h = s.health
        if (h != null) {
            if (h != health) health = h
            healthHistory = trim(healthHistory + HealthPoint(now, h.cpu, h.memFraction, h.load), now) { it.time }
        }
        val nc = s.netCounters
        if (nc != null) {
            val prev = prevNetCounters
            if (prev != null) LinkQualityPoint.between(prev, nc, now)?.let { linkQualityHistory = trim(linkQualityHistory + it, now) { p -> p.time } }
            prevNetCounters = nc
        }
        if (s.ports.isNotEmpty() && s.ports != ports) {
            ports = s.ports
            prefs.put("ports.$name", Kept.strings, ports.map { "${it.vpn} ${it.proto} ${it.portText}" })
        }
        if (s.ports.isNotEmpty()) noteSecondPort(s.ports)
        s.upkeep?.let { upkeepTime = System.nanoTime(); if (it != upkeep) upkeep = it }

        val st = state.copy()
        val happened = st.apply(s)
        state = st
        for (e in happened) addEvent(e)

        val down = rates.values.sumOf { it.down }
        val up = rates.values.sumOf { it.up }
        val online = onlineNames
        history = trim(history + TrafficPoint(now, down, up, online.size), now) { it.time }
        val per = deviceHistory.toMutableMap()
        for (n in online + deviceHistory.keys) {
            val r = rates[n]
            val hh = trim((per[n] ?: emptyList()) + TrafficPoint(now, r?.down ?: 0.0, r?.up ?: 0.0), now) { it.time }
            if (hh.all { it.down == 0.0 && it.up == 0.0 } && n !in online) per.remove(n) else per[n] = hh
        }
        deviceHistory = per

        s.usage?.let { takeUsage(it) }
        s.totals?.let { totals = it }
        if (s.days.isNotEmpty()) days = s.days.sortedBy { it.day }
        if (s.devInfo.isNotEmpty()) devInfo = devInfo + s.devInfo
    }

    /** The last 15 minutes: what's older goes (the first of them stays when nothing newer is there yet, as in the Swift). */
    private fun <T> trim(list: List<T>, now: Instant, time: (T) -> Instant): List<T> {
        val cutoff = now.plusSeconds(-900.0)
        val i = list.indexOfFirst { time(it) >= cutoff }
        return if (i > 0) list.drop(i) else list
    }
}
