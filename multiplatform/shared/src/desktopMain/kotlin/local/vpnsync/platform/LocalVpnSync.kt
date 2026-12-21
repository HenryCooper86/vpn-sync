package local.vpnsync.platform

import java.io.File
import java.util.Base64
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import local.vpnsync.cloud.CloudProvider
import local.vpnsync.ssh.ExportedServer
import local.vpnsync.ssh.HostKey
import local.vpnsync.ssh.OpenSSHKey
import local.vpnsync.tr

/**
 * The servers this computer's `vpn-sync` command knows, for importing them: as the command keeps them (and as the
 * Mac app's Export to Other Devices reads them, app/SettingsView.swift `exportedServer`):
 *
 * - `~/.config/vpn-sync/NAME.conf` (or `$VPN_SYNC_CONFIG_DIR`), shell assignments the command sources: HOST,
 *   SSH_USER (ubuntu), SSH_KEY (the key file's path), SSH_PORT (22), ALT_PORT, HOST_ALIAS (the name in lower case),
 *   JUMP and PRIVATE_IP, LIGHTSAIL_REGION and LIGHTSAIL_INSTANCE (the name), PROVIDER and PROVIDER_ID;
 * - `NAME.last-ip`, the address that answered last;
 * - `known_hosts`, the pinned host keys, under each server's HOST_ALIAS.
 *
 * The key files are read where they are, when [servers] or [scan] is called (that is, when importing), and never
 * copied anywhere.
 */
object LocalVpnSync {
    /** A server's file, and what came of it: the server, or why it can't be imported. */
    class Found(val name: String, val server: ExportedServer?, val problem: String?) {
        override fun toString(): String = "Found($name, ${server ?: problem})"
    }

    private val serverName = Regex("^[A-Za-z0-9_][A-Za-z0-9_-]{0,39}$")
    private val providers = setOf("hetzner", "digitalocean", "vultr", "tencent", "alibaba", "huawei")

    /** Where the command keeps its servers. */
    fun configDir(env: Map<String, String> = System.getenv(), home: File = File(System.getProperty("user.home"))): File =
        env["VPN_SYNC_CONFIG_DIR"]?.takeIf { it.isNotBlank() }?.let { File(it) } ?: File(home, ".config/vpn-sync")

    /** The servers that can be imported, by name. */
    fun servers(configDir: File = configDir(), home: File = File(System.getProperty("user.home"))): List<ExportedServer> =
        scan(configDir, home).mapNotNull { it.server }

    /** Every server's file, with the server or why it can't be imported, by name. */
    fun scan(configDir: File = configDir(), home: File = File(System.getProperty("user.home"))): List<Found> {
        val files = configDir.listFiles { f -> f.isFile && f.name.endsWith(".conf") }?.toList() ?: return emptyList()
        val known = try { File(configDir, "known_hosts").readText() } catch (_: Exception) { "" }
        return files.map { it.name.removeSuffix(".conf") }
            .filter { serverName.matches(it) }
            .sortedWith(String.CASE_INSENSITIVE_ORDER)
            .map { name -> found(name, configDir, home, known) }
    }

    private fun found(name: String, dir: File, home: File, known: String): Found {
        val v = try { config(File(dir, "$name.conf").readText(), home) } catch (_: Exception) { return Found(name, null, tr("incomplete settings")) }
        fun value(k: String) = v[k]?.takeIf { it.isNotEmpty() }
        val port = value("SSH_PORT")?.toIntOrNull()?.takeIf { it in 1..65535 } ?: 22
        val jump = value("JUMP")
        val privateIP = value("PRIVATE_IP")
        // (a server reached only through another one may have no address of its own)
        val host = value("HOST") ?: privateIP?.takeIf { jump != null }
        val keyPath = value("SSH_KEY")
        if (host == null || keyPath == null) return Found(name, null, tr("incomplete settings"))

        val keyFile = File(keyPath)
        val key = try { keyFile.readText() } catch (_: Exception) { return Found(name, null, tr("key file not found")) }
        try {
            OpenSSHKey.parse(key)
        } catch (e: Exception) {
            return Found(name, null, e.message ?: tr("The key file is damaged."))
        }

        val alias = value("HOST_ALIAS") ?: name.lowercase()
        val hostKey = pinned(known, alias) ?: return Found(name, null, tr("no host key pinned"))

        val lastIP = try {
            File(dir, "$name.last-ip").readText().trim().takeIf { it.isNotEmpty() && Regex("^[0-9A-Fa-f.:]{3,45}$").matches(it) }
        } catch (_: Exception) { null }
        val altPort = value("ALT_PORT")?.toIntOrNull()?.takeIf { it in 1..65535 && it != port }

        // its cloud as vpn-sync reads it: a provider named with a valid id wins over a Lightsail region
        val provider = value("PROVIDER")?.takeIf { it in providers }
        val providerID = value("PROVIDER_ID")?.takeIf { provider != null && idOK(provider, it) }
        val region = value("LIGHTSAIL_REGION")?.takeIf { Regex("^[A-Za-z0-9-]+$").matches(it) }
        val onProvider = provider != null && providerID != null
        val onLightsail = !onProvider && provider == null && value("PROVIDER").let { it == null || it == "lightsail" } && region != null

        return Found(name, ExportedServer(
            name = name, host = host, user = value("SSH_USER") ?: "ubuntu", port = port,
            jump = jump, privateIP = privateIP, lastIP = lastIP, hostKey = hostKey, key = key, altPort = altPort,
            region = if (onLightsail) region else null,
            instance = if (onLightsail) value("LIGHTSAIL_INSTANCE") ?: name else null,
            provider = if (onProvider) provider else null,
            providerID = if (onProvider) providerID else null,
        ), null)
    }

    /**
     * The assignments of a server's file as bash would leave them after sourcing it (the last one wins):
     * `KEY=value`, `KEY="value"` or `KEY='value'`, a `#` comment after an unquoted value, `$HOME`, `${HOME}` and a
     * leading `~/` in values. Nothing in it is run.
     */
    fun config(text: String, home: File): Map<String, String> {
        val out = mutableMapOf<String, String>()
        val assign = Regex("^(?:export\\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$")
        for (raw in text.lines()) {
            val line = raw.trim()
            if (line.isEmpty() || line.startsWith("#")) continue
            val m = assign.matchEntire(line) ?: continue
            val k = m.groupValues[1]
            var rest = m.groupValues[2]
            val value = when {
                rest.startsWith("\"") -> rest.drop(1).let { s ->
                    val end = s.indexOf('"').takeIf { it >= 0 } ?: s.length
                    expand(s.substring(0, end).replace("\\\"", "\""), home)
                }
                rest.startsWith("'") -> rest.drop(1).let { s -> s.substring(0, s.indexOf('\'').takeIf { it >= 0 } ?: s.length) }
                else -> {
                    val hash = Regex("\\s#").find(rest)?.range?.first
                    if (hash != null) rest = rest.substring(0, hash)
                    expand(rest.trim(), home)
                }
            }
            out[k] = value
        }
        return out
    }

    private fun expand(s: String, home: File): String {
        var r = s.replace("\${HOME}", home.path).replace("\$HOME", home.path)
        if (r == "~") r = home.path
        if (r.startsWith("~/")) r = home.path + r.substring(1)
        return r
    }

    /**
     * The host key pinned for [alias] in a known_hosts text: as `ssh` looks it up with HostKeyAlias (`alias`,
     * `[alias]:port`, or hashed `|1|salt|hash`), Ed25519 first (what the iPhone needs), then ECDSA, then RSA.
     * Revoked keys and certificate authorities aren't pins.
     */
    fun pinned(known: String, alias: String): String? {
        val keys = mutableListOf<String>()
        for (raw in known.lines()) {
            val line = raw.trim()
            if (line.isEmpty() || line.startsWith("#") || line.startsWith("@")) continue
            val f = line.split(Regex("\\s+"))
            if (f.size < 3) continue
            if (f[0].split(',').none { matches(it, alias) }) continue
            val k = "${f[1]} ${f[2]}"
            if (HostKey.parse(k) != null) keys += k
        }
        val order = listOf("ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521", "ssh-rsa")
        return keys.minByOrNull { k -> order.indexOf(k.substringBefore(' ')).let { if (it < 0) order.size else it } }
    }

    private fun matches(pattern: String, alias: String): Boolean {
        if (pattern.startsWith("|1|")) {
            val parts = pattern.split('|')
            if (parts.size != 4) return false
            return try {
                val mac = Mac.getInstance("HmacSHA1")
                mac.init(SecretKeySpec(Base64.getDecoder().decode(parts[2]), "HmacSHA1"))
                val want = Base64.getDecoder().decode(parts[3])
                mac.doFinal(alias.encodeToByteArray()).contentEquals(want)
            } catch (_: Exception) { false }
        }
        val host = if (pattern.startsWith("[")) pattern.removePrefix("[").substringBefore("]:") else pattern
        return host == alias
    }

    /** The provider's ids look like that (vpn-sync's prov_id_ok). */
    private fun idOK(provider: String, id: String): Boolean = when (provider) {
        "hetzner", "digitalocean" -> Regex("^[0-9]{1,19}$").matches(id)
        "vultr" -> Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(id)
        // REGION:ID, as vpn-sync's prov_id_ok (Tencent's lhins-…, Alibaba's 32 hex, Huawei's UUID)
        "tencent", "alibaba", "huawei" -> CloudProvider.valueOf(provider).isValidID(id)
        else -> false
    }
}
