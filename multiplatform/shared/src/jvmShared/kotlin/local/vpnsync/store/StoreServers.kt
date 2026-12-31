package local.vpnsync.store

// Getting servers in and out: a .vpnsync file (Store.importBundle and the import sheet on the iPhone), the desktop's
// own vpn-sync servers (the same path), a server added by hand (new here: its host key is shown and pinned once it's
// accepted, as ssh does), removing one, and a .vpnsync file for another device (as the Mac's Export to Other Devices). Also what
// the server's page fetches through the store: a device's profiles and the 24-hour report.

import java.time.Instant
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import local.vpnsync.cloud.APIKeyPair
import local.vpnsync.cloud.AWSKey
import local.vpnsync.cloud.CloudProvider
import local.vpnsync.cloud.FirewallPlan
import local.vpnsync.link.LinkType
import local.vpnsync.link.ShareLink
import local.vpnsync.model.ConnectionReport
import local.vpnsync.model.DemoReport
import local.vpnsync.model.ProfileFile
import local.vpnsync.model.Profiles
import local.vpnsync.model.ReachLog
import local.vpnsync.model.ReportIssue
import local.vpnsync.model.SSHError
import local.vpnsync.model.ServerConfig
import local.vpnsync.model.ServerList
import local.vpnsync.model.ServerPort
import local.vpnsync.model.StoreError
import local.vpnsync.model.Tar
import local.vpnsync.model.localizedStandardCompare
import local.vpnsync.model.plusSeconds
import local.vpnsync.platform.PickedFile
import local.vpnsync.ssh.ExportedServer
import local.vpnsync.ssh.HostKey
import local.vpnsync.ssh.OpenSSHKey
import local.vpnsync.ssh.SSHEndpoint
import local.vpnsync.ssh.ServerBundle
import local.vpnsync.tr

// MARK: a .vpnsync file

/** A file was opened or dropped: it waits for its passphrase (pendingImport); one that couldn't be read says so. */
fun Store.startImport(file: PickedFile?) {
    pendingImport = file?.bytes
    if (pendingImport == null) show(tr("Couldn't read that file."))
}

/** Asks for a .vpnsync file (Settings → Import Servers…); nothing happens when the user cancels. */
suspend fun Store.pickImport() {
    val f = platform.pickFile(listOf("vpnsync")) ?: return
    startImport(f)
}

/**
 * Opens the waiting file with its passphrase and takes its servers over; says how many and returns that. Throws with
 * what to show under the passphrase (a wrong one, a file that isn't one, a key this app can't use).
 */
suspend fun Store.openImport(passphrase: String): Int = withContext(main) {
    val data = pendingImport ?: throw ServerBundleNotWaiting()
    // the key derivation takes a moment: off the main thread
    val payload = withContext(Dispatchers.Default) { ServerBundle.open(data, passphrase) }
    // (the sheet was cancelled, or another file came, while it was being opened: this one isn't taken)
    if (pendingImport !== data) throw ServerBundleNotWaiting()
    val n = importExported(payload.servers, payload.aws, payload.tokens)
    pendingImport = null
    show(if (n == 1) tr("Imported 1 server.") else tr("Imported %lld servers.", n))
    n
}

/** openImport without a file waiting (it was cancelled meanwhile). */
class ServerBundleNotWaiting : Exception(tr("Couldn't read that file."))

/**
 * Takes over exported servers (a .vpnsync file's, or the desktop's own vpn-sync's), all or none: their keys and the
 * provider keys and tokens go to the secret store, the rest to the settings. A newer import replaces servers with the
 * same name, and one the Mac renamed. Returns how many were added or updated.
 */
suspend fun Store.importExported(servers: List<ExportedServer>, aws: AWSKey? = null, tokens: Map<String, String>? = null): Int = withContext(main) {
    if (demo) throw StoreError.Failed(tr("Not available with the made-up demo servers."))
    for (e in servers) withContext(io) { OpenSSHKey.parse(e.key) }          // refuse keys this app can't use
    val before = servers.map { Pair(it.name, keychain.key(it.name)) }
    // only the providers' tokens this app knows, and no empty one (nor a Tencent or Alibaba key that isn't "KEYID:SECRET")
    val known = CloudProvider.withTokens.mapNotNull { p ->
        tokens?.get(p.name)?.takeIf { it.isNotEmpty() && (!p.isKeyed || APIKeyPair.parse(it) != null) }?.let { Pair(p, it) }
    }
    val tokensBefore = known.map { Pair(it.first, keychain.token(it.first)) }
    val awsBefore = keychain.aws()
    try {
        for (e in servers) keychain.setKey(e.key, e.name)
        if (aws != null) keychain.setAWS(aws)
        for ((p, t) in known) keychain.setToken(t, p)
    } catch (e: Exception) {
        for ((n, k) in before) { if (k != null) runCatching { keychain.setKey(k, n) } else keychain.deleteKey(n) }
        if (aws != null) { if (awsBefore != null) runCatching { keychain.setAWS(awsBefore) } else keychain.deleteAWS() }
        for ((p, t) in tokensBefore) { if (t != null) runCatching { keychain.setToken(t, p) } else keychain.deleteToken(p) }
        throw e
    } finally {
        secretsChanged += 1
    }
    val merged = ServerList.merge(this@importExported.servers, servers)
    for (e in servers) disconnect(e.name)
    for ((old, new) in merged.renamed) {
        dropSetup(old)
        dropLive(old)
        disconnect(old)
        keychain.deleteKey(old)
        moveKept(old, new)
        thisDevice?.renamed(old, new)
        val log = reachLog(old).file
        withContext(io) { if (log.exists()) { log.renameTo(reachLog(new).file); log.delete() } }
        forgetCloud(old)
    }
    setServers(merged.servers)
    save()
    for (s in merged.servers) addLive(s.name)
    for (s in servers) live[s.name]?.restart()
    // a setup that was going under the old name is followed under the new one
    for ((_, new) in merged.renamed) resumeSetUp(new)
    servers.size
}

/** Forgets a server on this device, with its key and what's kept about it. The server itself isn't touched. */
fun Store.remove(name: String) {
    thisDevice?.forget(name)
    dropSetup(name)
    dropLive(name)
    disconnect(name)
    setServers(servers.filter { it.name != name })
    keychain.deleteKey(name)
    secretsChanged += 1
    for (k in Kept.perServer) prefs.remove(k + name)
    reachLog(name).file.delete()
    forgetCloud(name)
    if (servers.isEmpty()) { removeLightsailKey(); for (p in CloudProvider.withTokens) removeToken(p) }
    save()
}

/** Another server got [name]: nothing of the one before it stays, not its devices, traffic or ports. Its key and address are already the new one's. */
internal fun Store.startAfresh(name: String) {
    thisDevice?.forget(name)
    dropLive(name)
    for (k in Kept.perServer) prefs.remove(k + name)
    reachLog(name).file.delete()
    addLive(name)
}

// MARK: a server added by hand

/**
 * A server added by hand, not saved yet: its host key, for the user to compare with the server's own
 * (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`) and accept. The private key stays in memory until then.
 */
class NewServer internal constructor(
    val name: String,
    val host: String,
    val port: Int,
    val user: String,
    /** "ssh-ed25519 AAAA…": what is pinned once it's accepted. */
    val hostKey: String,
    /** "SHA256:…", as ssh shows it. */
    val fingerprint: String,
    /** "ssh-ed25519", "ecdsa-sha2-nistp256", "ssh-rsa"… */
    val hostKeyType: String,
    internal val key: OpenSSHKey,
    internal val pem: String,
) {
    /** Never the key. */
    override fun toString(): String = "NewServer($name, $user@$host:$port, $fingerprint)"
}

/**
 * Step one of adding a server by hand: checks what was typed, reads the private key (pasted or from a file; Ed25519,
 * ECDSA or RSA in OpenSSH format, without a passphrase) and asks the server for its host key. Nothing is saved: show
 * [NewServer.fingerprint] and call [acceptHostKey] when the user accepts it.
 */
suspend fun Store.addServerByHand(name: String, host: String, port: Int, user: String, keyText: String): NewServer = withContext(main) {
    if (demo) throw StoreError.Failed(tr("Not available with the made-up demo servers."))
    val n = name.trim()
    val h = host.trim()
    val u = user.trim()
    if (n.isEmpty()) throw StoreError.Failed(tr("Give the server a name."))
    if (server(n) != null) throw StoreError.Failed(tr("A server named %@ is already saved. Open it to finish setting it up; to start over, remove it first.", n))
    if (h.isEmpty() || h.any { it.isWhitespace() }) throw StoreError.Failed(tr("Type the server's address."))
    if (port !in 1..65535) throw StoreError.Failed(tr("The SSH port is a number from 1 to 65535."))
    if (u.isEmpty() || u.any { it.isWhitespace() }) throw StoreError.Failed(tr("Type the user to log in as."))
    val key = withContext(io) { OpenSSHKey.parse(keyText) }
    val hk = connector.hostKey(h, port)
    NewServer(n, h, port, u, hk.line, hk.fingerprint, hk.type, key, keyText)
}

/** A server added by hand: what was said, and whether it has no VPN Sync server tools yet (so Set Up This Server is next). */
data class AddedServer(val text: String, val needsSetUp: Boolean)

/** [addServer], for the words alone. */
suspend fun Store.acceptHostKey(s: NewServer): String = addServer(s).text

/**
 * Step two, once the user accepted the host key: logs in once with it pinned, checks whether VPN Sync's server tools
 * answer, then saves the server and its key. A server without the tools is saved too: Set Up This Server puts them on
 * it. Says so and returns what it said; throws with what went wrong (nothing is saved then).
 */
suspend fun Store.addServer(s: NewServer): AddedServer = withContext(main) {
    if (server(s.name) != null) throw StoreError.Failed(tr("A server named %@ is already saved. Open it to finish setting it up; to start over, remove it first.", s.name))
    val c = connector.connect(SSHEndpoint(s.host, s.port, s.user, s.key, s.hostKey), null, 12.seconds)
    var missing = false
    try {
        val sudo = if (s.user == "root") "" else "sudo -n "
        val r = c.run(sudo + "/usr/local/sbin/vpn-update status", timeout = 30.seconds)
        if (r.code < 0) throw SSHError.Closed
        val said = (r.stderr + "\n" + r.text).lowercase()
        // not there at all (an older vpn-update that answers with its usage is there: its page says to update it)
        missing = r.code == 127 || said.contains("command not found") || said.contains("no such file")
        if (!missing && r.code != 0 && (said.contains("password is required") || said.contains("a terminal is required") || said.contains("not in the sudoers"))) {
            throw StoreError.Failed(tr("%@ asks for a password for sudo. VPN Sync needs a login that runs its server tools with sudo without a password, or root.", s.name))
        }
    } finally {
        c.close()
    }
    if (server(s.name) != null) throw StoreError.Failed(tr("A server named %@ is already saved. Open it to finish setting it up; to start over, remove it first.", s.name))
    keychain.setKey(s.pem, s.name)
    secretsChanged += 1
    val cfg = ServerConfig(s.name, s.host, s.user, s.port, hostKey = s.hostKey)
    setServers((servers + cfg).sortedWith { a, b -> localizedStandardCompare(a.name, b.name) })
    save()
    addLive(s.name).start()
    val text = if (missing) tr("Added %@. VPN Sync's server tools aren't on it yet: set it up next.", s.name) else tr("Added %@.", s.name)
    show(text)
    AddedServer(text, missing)
}

// MARK: a .vpnsync file for another device

/** A passphrase to seal an export with: 4 groups of 4 letters and digits, shown once. */
fun Store.newPassphrase(): String = ServerBundle.makePassphrase()

/**
 * The saved servers [names] with their keys, sealed with [passphrase] for another device (the Mac's format, so the iPhone
 * app and this one open it). With [includeAWS] the Lightsail key goes along, with [includeTokens] the tokens of the
 * providers those servers are on. Never in demo mode.
 */
suspend fun Store.exportBundle(names: List<String>, includeAWS: Boolean, includeTokens: Boolean, passphrase: String): ByteArray = withContext(main) {
    if (demo) throw StoreError.Failed(tr("Not available with the made-up demo servers."))
    val chosen = servers.filter { it.name in names }
    if (chosen.isEmpty()) throw StoreError.Failed(tr("Choose at least one server to export."))
    val out = chosen.map { s ->
        val pem = keychain.key(s.name) ?: throw StoreError.NoKey(s.name)
        // the iPhone reads OpenSSH Ed25519 keys only, and refuses the whole file for any other: a PuTTY Ed25519 key goes
        // in OpenSSH's format (RSA and ECDSA can't; the export sheet marks those servers)
        val key = try { OpenSSHKey.parse(pem).toOpenSSH() } catch (e: Exception) { null } ?: pem
        ExportedServer(s.name, s.host, s.user, s.port, s.jump, s.privateIP, s.lastIP, s.hostKey, key, s.altPort,
            s.region, s.instance, s.provider, s.providerID)
    }
    val aws = if (includeAWS) keychain.aws() else null
    val providers = chosen.mapNotNull { provider(it.name) }.toSet()
    val tokens = if (!includeTokens) null else CloudProvider.withTokens.filter { it in providers }
        .mapNotNull { p -> keychain.token(p)?.let { Pair(p.name, it) } }.toMap().ifEmpty { null }
    withContext(Dispatchers.Default) { ServerBundle.seal(out, aws, tokens, passphrase) }
}

/**
 * The saved servers [names], and those they're reached through, with their keys, as a TV gets them (docs/tv-app.md): what
 * it connects with, and nothing of their cloud.
 */
suspend fun Store.serversForTv(names: List<String>): List<ExportedServer> = withContext(main) {
    if (demo) throw StoreError.Failed(tr("Not available with the made-up demo servers."))
    withJumps(names).mapNotNull { server(it) }.map { s ->
        val pem = withContext(io) { keychain.key(s.name) } ?: throw StoreError.NoKey(s.name)
        ExportedServer(s.name, s.host, s.user, s.port, s.jump, s.privateIP, s.lastIP, s.hostKey, pem, s.altPort)
    }
}

/** [names] with the servers they're reached through. */
fun Store.withJumps(names: List<String>): List<String> {
    val out = names.filter { server(it) != null }.toMutableList()
    var i = 0
    while (i < out.size) { server(out[i++])?.jump?.let { j -> if (j !in out && server(j) != null) out += j } }
    return servers.map { it.name }.filter { it in out }
}

/** The file name the export is offered under. */
const val EXPORT_FILE_NAME = "VPN Sync servers.vpnsync"

// MARK: what the server's page fetches

/**
 * Downloads one device's profile files (vpn-export-profiles --device, a plain tar) into a private folder, ready to
 * share or show as a QR code. Old downloads are removed first.
 */
suspend fun Profiles.fetch(device: String, server: String, store: Store): List<ProfileFile> = withContext(store.main) {
    val files = if (store.demo) Profiles.demoFiles(device, server) else {
        val r = store.run(server, command(device), timeout = 60)
        if (r.code < 0) throw SSHError.Closed
        if (r.code != 0) throw StoreError.Failed(r.stderr.ifEmpty { tr("Couldn't get %@'s profiles.", device) })
        withContext(store.io) { Tar.read(r.stdout) }
    }
    withContext(store.io) { save(files, store.profilesDir) }
}

private val LINKS = setOf(LinkType.Reality, LinkType.Hysteria2, LinkType.Shadowsocks)

/**
 * One device's profiles as text, by type, in the order a choice lists them; empty when it has none that can be used. One
 * fetch brings them all. Read from the server and never written here.
 */
suspend fun Store.deviceProfiles(server: String, device: String): Map<LinkType, String> = withContext(main) {
    val files = if (demo) Profiles.demoFiles(device, server) else {
        val r = run(server, Profiles.command(device), timeout = 60)
        if (r.code < 0) throw SSHError.Closed
        if (r.code != 0) throw StoreError.Failed(r.stderr.ifEmpty { tr("Couldn't get %@'s profiles.", device) })
        withContext(io) { Tar.read(r.stdout) }
    }
    val found = mutableMapOf<LinkType, String>()
    for ((path, data) in files) {
        val (addon, file) = ProfileFile.place(path)
        val type = when {
            addon == null && file == "$device.conf" -> LinkType.WireGuard
            addon == "amneziawg" && file == "amneziawg-$device.conf" -> LinkType.AmneziaWG
            // (Reality's own folder; its XHTTP links are an add-on's place, "reality-xhttp", and left out)
            addon == null && file == "$device.txt" -> LinkType.Reality
            addon == null && file == "$device.ovpn" -> LinkType.OpenVPN
            addon == "hysteria2" && file == "hysteria2-$device.txt" -> LinkType.Hysteria2
            addon == "shadowsocks" && file == "shadowsocks-$device.txt" -> LinkType.Shadowsocks
            else -> continue
        }
        val text = data.decodeToString()
        // a link's file with no link in it is no profile; one that has a link this app can't read is one that can't be used
        if (type in LINKS && !ShareLink.holdsLink(text, type)) continue
        if (type !in found) found[type] = text
    }
    found.toSortedMap()
}

/**
 * One device's own WireGuard profile as text, or null when it has none. Read from the server and never written here: for
 * a TV that gets it ([local.vpnsync.tv.TvSender]).
 */
suspend fun Store.wireGuardProfile(server: String, device: String): String? = deviceProfiles(server, device)[LinkType.WireGuard]

/** The 24-hour (3-day, 7-day) report, with the ports the provider's firewall keeps out when this device can tell. */
suspend fun Store.loadReport(name: String, ports: List<ServerPort>, hours: Int = 24): ConnectionReport = withContext(main) {
    val text = try {
        tool(name, "/usr/local/sbin/vpn-report show --hours $hours", timeout = 60)
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        // sudo or the shell says so when the tool isn't there
        val m = said(e)
        if (m.contains("not found", ignoreCase = true) || m.contains("No such file")) {
            throw StoreError.Failed(tr("%@'s server tools are older than this app. Choose Set Up This Server… in its menu to update them.", name))
        }
        throw e
    }
    var r = ConnectionReport.parse(text) ?: throw StoreError.Failed(tr("The report couldn't be read."))
    val c = cloud(name)
    if (c != null) {
        val fws = try { withContext(io) { c.firewalls() } } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
        if (fws != null) {
            for (p in ports) {
                if (p.vpn == "ssh" || p.vpn == "ssh2" || !FirewallPlan.isClosed(p, fws)) continue
                // (a rule the owner narrowed to some sources is theirs, not a closed port: the Mac's report doesn't count it either)
                if (FirewallPlan.opening(p, fws) is FirewallPlan.Opening.Restricted) continue
                r = r.copy(issues = listOf(ReportIssue(ReportIssue.Level.bad, "fwclosed", listOf(p.vpn, p.proto, p.portText))) + r.issues)
            }
        }
    }
    r
}

/** The blocking checks this device made of a server in the last [hours] (made-up ones in demo mode). */
suspend fun Store.reachChecks(name: String, hours: Int = 24): List<ReachLog.Check> {
    val now: Instant = clock()
    if (demo) return DemoReport.checks(name, now)
    return withContext(io) { reachLog(name).checks(now.plusSeconds(-hours * 3600.0)) }
}

/** Whether the iPhone app can use [name]'s key: only an Ed25519 one (it is written for it on export). A key that can't be read isn't flagged. */
fun Store.keyWorksOnIPhone(name: String): Boolean {
    return try {
        val pem = keychain.key(name) ?: return true
        OpenSSHKey.parse(pem).toOpenSSH() != null
    } catch (e: Exception) { true }
}
