package local.vpnsync.model

import java.time.Instant

// What the made-up servers answer (demo mode): from DemoData, and everything else
// just succeeds. A few switches are kept while the app runs, so turning them on shows.
// (Used from the main thread only, as the Swift version is.)

object DemoAnswers {
    private val secondPort = mutableMapOf<String, Int>("Frankfurt" to SSHPort.usual)
    private val invites = mutableMapOf<String, MutableMap<String, Instant>>()         // server: device: until
    /** What each server's pages say to everyone: the text, when it ends (epoch, 0: never), and where to ask. */
    private class Said(var text: String = "", var until: Long = 0, var contact: String = "")
    private val said = mutableMapOf<String, Said>()
    private val updated = mutableSetOf<String>()
    private val secured = mutableSetOf<String>()
    private val coverSite = mutableMapOf<String, String>()                           // server: the site Reality is set to
    private var demoFlip = false
    private val hardened = mutableSetOf<String>()                                    // vpn-audit --harden was run here
    private class Alerts(var kind: String = "", var beat: String? = null)              // only what's shown: never an address or a token
    private val alerts = mutableMapOf<String, Alerts>()
    private val ddns = mutableMapOf<String, Pair<String, String>>()                  // server: provider, name
    private class Guard(var allowance: Long, var counts: String, var used: Long, var kept: List<String>)
    private val guards = mutableMapOf<String, Guard>()
    /** The privacy switches, as vpn-privacy's words: apart, who, dns, provider, logs, days, internals. */
    private val privacy = mutableMapOf<String, MutableList<String>>()
    /** Reach Home: how it is (on, off, waiting, mac), nas, printer, camera (on or off), who (apart with |), the three names. */
    private val home = mutableMapOf<String, MutableList<String>>()

    /** The devices on AmneziaWG's stronger disguise, by server. */
    private val disguises = mutableMapOf<String, List<String>>()
    private fun stronger(server: String): List<String> = disguises[server] ?: DemoData.server(server)?.devices?.take(2)?.map { it.name }.orEmpty()
    /** The made-up servers have no AmneziaWG (for pictures and tests). */
    var disguiseMissing = false
    /** Their stronger disguise is of version 2, until it's renewed (for pictures and tests). */
    var disguiseOld = false

    /** Two Servers in a Row: each device's way in and out, and whether it has connected that way. */
    private val relays = mutableMapOf<String, Triple<String, String, Boolean>>()
    private fun relaysStart() { relays.clear(); relays["alex-iphone"] = Triple("Tokyo", "Frankfurt", true) }

    /** Choose Sites: each device's choice ("but cn bank.example.com"), by server/device. */
    private val sites = mutableMapOf<String, String>()
    /** What every device starts with there: "" the sample's own, "off" subscriptions off, else a choice (for pictures and tests). */
    var sitesStart = ""

    init { relaysStart() }

    /** The server whose tools are made too old for the care that came with 1.12.0 and later (the others answer it). */
    const val oldTools = "Oregon"
    /** The first server's backup, as the server would send it: a tar.gz that starts with its manifest (made up). */
    private const val backup = "H4sICKANImsC/3BsYWluLnRnegDt00EOgjAQQNGuOUUvAJnW0upxCNRAgoUAen4J7nQtRv1vM8nMcvIvVerOcV7UG8nKO7fN1fNcj14ZV1oXgrhtH0qxSovawXVeqklr9afqKVZLbLQV63Njc+OzmJpx6NKizelYlKYwIkXImnjr6qjHdkgxU/gRj7fO6qP9y0v/ByP0v4c29v1AzwAAAAAAAAAAAAAAAF/rDuUHlhsAKAAA"

    private fun relayLines(name: String, words: List<String>, now: Instant): List<String> {
        fun at(server: String) = DemoData.server(server)?.ip ?: "198.51.100.1"
        val device = words.getOrNull(1).orEmpty()
        when (words.firstOrNull()) {
            "where" -> return listOf("WHERE\t${at(name)}\t51820")
            "pass" -> { relays[device] = Triple(name, words[2], false); return listOf("PASS\t51900\t${at(name)}") }
            "unpass" -> relays.remove(device)
            "status" -> {
                val out = relays.filterValues { it.first == name }
                val into = relays.filterValues { it.second == name }
                return out.values.map { it.second }.distinct().map { "RELAY\t51900\t${at(it)}\t51820\t$it" } +
                    out.map { "FIRST\t${it.key}\t${it.value.second}" } +
                    into.map { "SECOND\t${it.key}\t${it.value.first}\t${at(it.value.first)}\t51900\t0\t${if (it.value.third) now.epochSecond - 20 else 0}" }
            }
        }
        return emptyList()
    }

    /** Forgets what was switched on while the app ran (for tests, and for leaving the demo). */
    fun reset() {
        secondPort.clear(); secondPort["Frankfurt"] = SSHPort.usual
        invites.clear(); said.clear(); updated.clear(); secured.clear(); coverSite.clear(); demoFlip = false
        hardened.clear(); alerts.clear(); ddns.clear(); guards.clear(); privacy.clear(); home.clear()
        sites.clear(); sitesStart = ""
        disguises.clear(); disguiseMissing = false; disguiseOld = false
        relaysStart()
    }

    /** [now]: the demo's clock (the store's, so a test can fix it). */
    fun run(name: String, command: String, now: Instant = Instant.now(), stdin: ByteArray? = null): CommandResult {
        var lines: List<String> = emptyList()
        val ip = DemoData.server(name)?.ip ?: "198.51.100.1"
        /** The words after a tool's name, without their quotes. */
        fun words(tool: String): List<String>? {
            val i = command.indexOf("$tool ")
            if (i < 0) return null
            return command.substring(i + tool.length + 1).split(" ").filter { it.isNotEmpty() }.map { it.replace("'", "") }
        }
        val sub = words("vpn-sub")
        val upd = words("vpn-update")
        val ssh = words("vpn-ssh-port")
        val rekey = words("vpn-rekey")
        val reality = words("vpn-reality")
        val notify = words("vpn-notify")
        val dyn = words("vpn-ddns")
        val guard = words("vpn-usage guard")
        val switches = words("vpn-privacy")
        val atHome = words("vpn-home")
        val relay = words("vpn-relay")
        val strong = words("vpn-addon")?.takeIf { it.firstOrNull() == "strong" }
        val info = words("vpn-addon")?.takeIf { it.firstOrNull() == "info" }
        if (name == oldTools) {
            val tool = listOf("vpn-audit", "vpn-notify", "vpn-ddns", "vpn-backup", "vpn-usage guard", "vpn-privacy", "vpn-home").firstOrNull { command.contains(it) }
            if (tool != null) return CommandResult(if (tool == "vpn-usage guard") 64 else 127, ByteArray(0),
                if (tool == "vpn-usage guard") "usage: vpn-usage report | pause | resume" else "bash: $tool: command not found")
        }
        if (command.contains("vpn-backup create")) return CommandResult(0, java.util.Base64.getDecoder().decode(backup), "")
        else if (switches != null) {
            // three are on until they're changed, and what is chosen is remembered
            val kept = privacy.getOrPut(name) { "on same on quad9 off 1 on".split(" ").toMutableList() }
            val value = switches.getOrNull(1)
            if (value != null) when (switches[0]) {
                "apart" -> { kept[0] = value; if (switches.size > 3) kept[1] = if (switches[3] == "on") "same" else "all" }
                "dns" -> { kept[2] = if (value == "off") "off" else "on"; if (value != "off") kept[3] = value }
                "logs" -> { kept[4] = if (value == "off") "off" else "on"; if (value != "off") kept[5] = value }
                "internals" -> kept[6] = value
            }
            val (apart, who, dns, provider, logs) = kept
            lines = listOf("apart\t$apart\t$who", "dns\t$dns\t$provider", "logs\t$logs\t${kept[5]}", "internals\t${kept[6]}\t-").map { "PRIVACY\t$it\t-" }
        }
        else if (atHome != null) lines = homeLines(name, atHome, now)
        else if (relay != null) {
            if (name == oldTools) return CommandResult(127, ByteArray(0), "bash: vpn-relay: command not found")
            lines = relayLines(name, relay, now)
        }
        else if (info != null) lines = DemoData.serviceInfo(info.getOrNull(1) ?: "", name)
        else if (strong != null) {
            // two use the stronger disguise, one of them without its new profile
            if (name == oldTools) return CommandResult(64, ByteArray(0), "usage: vpn-addon list | status")
            if (disguiseMissing) return CommandResult(66, ByteArray(0), "vpn-addon: AmneziaWG isn't installed")
            var on = stronger(name)
            if (strong.getOrNull(1) == "use" || strong.getOrNull(1) == "not") {
                val these = strong.drop(2)
                on = on.filter { it !in these } + (if (strong[1] == "use") these else emptyList())
                disguises[name] = on
            }
            if (strong.getOrNull(1) == "renew") disguiseOld = false
            lines = DemoData.disguise(name, on, now).map { if (disguiseOld && it.startsWith("STRONG\t") && on.isNotEmpty()) "$it\told" else it }
        }
        else if (command.contains("vpn-audit")) {
            if (command.contains("--harden")) hardened += name
            val fixed = name in hardened
            lines = listOf(
                if (fixed) Triple("ok", "ssh_password", "SSH password login is disabled (key-only)") else Triple("warn", "ssh_password", "SSH password login is enabled — disable it for key-only access"),
                Triple("ok", "ssh_root", "SSH root login is restricted (key-only)"),
                Triple("ok", "fail2ban", "fail2ban active (14 SSH IPs banned total)"),
                Triple("warn", "auto_updates", "Automatic security updates are not enabled — install Security updates from Add-ons"),
                if (fixed) Triple("ok", "file_perms", "VPN keys, tokens and passwords are readable only by root (or the service that needs them)")
                else Triple("fail", "file_perms", "Others can read secrets: /etc/vpn-sync/notify.json (644) /var/lib/vpn-sync/usage (755)"),
                Triple("ok", "key_age", "VPN keys age: 41d"),
                Triple("ok", "ports", "Public TCP listening ports: 22 443 8443"),
                Triple("warn", "reality_port", "Reality is on TCP 8443: on another port than 443 a server's IP address is blocked more easily. Moving it gives every device a new link"),
                Triple("ok", "reality_site", "Reality looks like www.microsoft.com"),
                if (fixed) Triple("ok", "mptcp", "MPTCP is off in the kernel") else Triple("warn", "mptcp", "MPTCP is on in the kernel and no VPN needs it (CVE-2026-98432): hardening turns it off"),
            ).map { "AUDIT\t${it.first}\t${it.second}\t${it.third}" }
        }
        else if (notify != null) {
            val sent = now.epochSecond - 600
            val a = alerts.getOrPut(name) { Alerts() }
            when (notify.firstOrNull()) {
                "set" -> a.kind = try { kotlinx.serialization.json.Json.parseToJsonElement(stdin?.decodeToString() ?: "").let { (it as kotlinx.serialization.json.JsonObject)["kind"] }
                    ?.let { (it as kotlinx.serialization.json.JsonPrimitive).content } ?: "webhook" } catch (_: Exception) { "webhook" }
                "off" -> a.kind = ""
                "heartbeat" ->
                    if (notify.getOrNull(1) == "set") {
                        val url = try { kotlinx.serialization.json.Json.parseToJsonElement(stdin?.decodeToString() ?: "").let { (it as kotlinx.serialization.json.JsonObject)["url"] }
                            ?.let { (it as kotlinx.serialization.json.JsonPrimitive).content } } catch (_: Exception) { null }
                        a.beat = url?.let { runCatching { java.net.URI(it).host }.getOrNull() } ?: "hc-ping.com"
                    } else a.beat = null
            }
            lines = listOfNotNull(if (a.kind.isNotEmpty()) "NOTIFY\ton\t${a.kind}\t$name\t$sent\t-" else "NOTIFY\toff", a.beat?.let { "HEARTBEAT\t$it\t$sent\t-" })
        }
        else if (dyn != null) {
            when (dyn.firstOrNull()) {
                "set" -> if (dyn.size > 2) ddns[name] = dyn[1] to dyn[2]
                "off" -> ddns.remove(name)
            }
            lines = listOf(ddns[name]?.let { "DDNS\ton\t${it.first}\t${it.second}\t$ip\t$ip\t${now.epochSecond}\t-" } ?: "DDNS\toff")
        }
        else if (guard != null) {
            val month = ServerGuard.usedArguments(0, now).split(" ").last()
            fun value(k: String): String? = guard.indexOf(k).takeIf { it >= 0 }?.let { guard.getOrNull(it + 1) }
            when (guard.firstOrNull()) {
                "on" -> guards[name] = Guard(value("--allowance")?.toLongOrNull() ?: 0, value("--counts") ?: "both", value("--used")?.toLongOrNull() ?: 0,
                    (value("--keep") ?: "").split(",").filter { it.isNotEmpty() })
                "used" -> guard.getOrNull(1)?.toLongOrNull()?.let { u -> guards[name]?.used = u }
                "off" -> guards.remove(name)
            }
            lines = listOf(guards[name]?.let { "GUARD\ton\t${it.allowance}\t${it.counts}\t${it.used}\t$month\t${now.epochSecond}\t0\t${if (it.kept.isEmpty()) "-" else it.kept.joinToString(",")}" } ?: "GUARD\toff")
        }
        else if (command.contains("vpn-export-profiles --list")) lines = DemoData.deviceList(name)
        else if (command.contains("vpn-usage report")) lines = DemoData.usage(name, now)
        else if (command.contains("vpn-usage history")) lines = DemoData.history(name, command.substringAfter("vpn-usage history").split(" ").filter { it.isNotEmpty() }.map { it.replace("'", "") }, now)
        else if (sub?.firstOrNull() == "sites") {
            if (name == oldTools) return CommandResult(64, ByteArray(0), "usage: vpn-sub status | link NAME | rotate NAME")
            if (sitesStart == "off") return CommandResult(66, ByteArray(0), "vpn-sub: subscriptions are off")
            val device = name + "/" + (sub.getOrNull(1) ?: "")
            if (sub.size > 2) sites[device] = sub.drop(2).joinToString(" ") { it.removePrefix("@") }
            lines = DemoData.sites(sites[device] ?: sitesStart)
        }
        else if (sub != null) {
            val f = sub
            val device = f.getOrNull(1) ?: ""
            when (f.firstOrNull()) {
                "invite" -> {
                    val hours = f.getOrNull(f.indexOf("--hours") + 1)?.let { swiftDouble(it) } ?: 24.0
                    invites.getOrPut(name) { mutableMapOf() }[device] = now.plusSeconds(hours * 3600)
                    lines = listOf(DemoData.setupLink(device, name))
                }
                "uninvite" -> invites[name]?.remove(device)
                "page" -> lines = listOf("https://$ip:8446/u/" + (device + "-page-demo-demo-demo-demo-demo-demo-demo").filter { it.isLetterOrDigit() || it == '-' }.take(43))
                "notice" -> {
                    val n = said.getOrPut(name) { Said() }
                    when (f.getOrNull(1)) {
                        "set" -> {
                            n.text = stdin?.decodeToString()?.trimEnd('\n') ?: ""
                            val days = f.getOrNull(3)?.toLongOrNull()
                            n.until = if (days != null) now.epochSecond + days * 86_400 else 0
                        }
                        "clear" -> { n.text = ""; n.until = 0 }
                        else -> {}
                    }
                    lines = noticeLines(n)
                }
                "contact" -> {
                    val n = said.getOrPut(name) { Said() }
                    when (val c = f.getOrNull(1)) { null, "show" -> {}; "clear" -> n.contact = ""; else -> n.contact = c }
                    lines = noticeLines(n)
                }
                "invites" -> lines = (invites[name] ?: emptyMap<String, Instant>()).map { "INVITE\t${it.key}\t${it.value.epochSecond}\t0" }
                else -> lines = DemoData.subscription(f.firstOrNull() ?: "", device, name)
            }
        }
        else if (upd != null) {
            val f = upd
            if (f.firstOrNull() == "apply") {
                updated.add(name)
                lines = listOf("UPDATED\txray\t26.10.2\t26.11.9")
            } else if (f.firstOrNull() == "security") {
                secured.add(name)
                lines = listOf("fetching the package lists", "SECURED\t2\t0", "REBOOT\t0")
            } else {
                lines = if (name in updated) DemoData.upkeep().map { it.replace("26.10.2", "26.11.9").replace("26.11.9\t1", "26.11.9\t0") }
                        else DemoData.upkeep()
                if (name in secured) lines = lines.map { if (it.startsWith("SECURITY\t")) "SECURITY\t0" else it }
            }
        }
        else if (ssh != null) {
            when (ssh.firstOrNull()) {
                "on" -> secondPort[name] = ssh.getOrNull(1)?.toIntOrNull() ?: SSHPort.usual
                "off" -> secondPort.remove(name)
                else -> {}
            }
            lines = listOf(secondPort[name]?.let { "SSHPORT\ton\t$it" } ?: "SSHPORT\toff")
        }
        else if (reality != null) {
            if (reality.firstOrNull() == "set") reality.getOrNull(2)?.let { coverSite[name] = it }
            lines = DemoData.coverSites(coverSite[name] ?: DemoData.coverSite)
        }
        else if (command.endsWith(DynamicDNS.pocketIDNameCommand)) lines = listOf("NAME=" + DemoData.pocketIDName(name))
        else if (command.endsWith("/vpn-status")) lines = DemoData.snapshot(name, now)
        else if (rekey != null) lines = listOf("REKEYED=${rekey.firstOrNull() ?: ""}")
        else if (command.contains("vpn-report networks")) lines = DemoData.networks(now)
        else if (command.contains("vpn-report show")) lines = DemoData.report(name, now)
        else if (command.contains("vpn-endpoint-sync")) lines = listOf("up to date: all configs use $ip", "ENDPOINT=$ip")
        else if (command.contains("vpn-export-profiles --hashes")) {
            // the first device's WireGuard profile looks changed on every other check
            val flip = demoFlip; demoFlip = !flip
            lines = DemoData.deviceList(name).withIndex().flatMap { (i, l) ->
                val n = l.split("\t").drop(1).firstOrNull { it.isNotEmpty() } ?: "device"
                listOf("FILE\t$n\topenvpn\to-$n",
                    "FILE\t$n\twireguard\t${if (i == 0 && flip) "changed" else "same"}$n")
            }
        }
        return CommandResult(0, lines.joinToString("\n").toByteArray(Charsets.UTF_8), "")
    }

    /** Connected through a Raspberry Pi with two things shared, as the Mac's demo has it (demo/main.swift "at-home"). */
    private fun homeLines(server: String, words: List<String>, now: Instant): List<String> {
        val p = home.getOrPut(server) { mutableListOf("on", "on", "on", "off", "@Alex", "nas", "printer", "camera") }
        val at = listOf("192.168.1.20", "192.168.1.31", "192.168.1.40")
        fun index(of: String?): Int = at.indexOf(of).let { if (it >= 0) it else p.subList(5, 8).indexOf(of) }
        when (words.firstOrNull()) {
            "setup", "code" -> {
                if (words[0] == "setup") p[0] = if (words.getOrNull(1) == "mac") "mac" else if (words.getOrNull(1) == "router") "router" else "waiting"
                val code = if (p[0] == "router") listOf("[Interface]", "PrivateKey = ZGVtbw==", "Address = 10.80.77.2/32", "MTU = 1380", "",
                    "[Peer]", "PublicKey = ZGVtbw==", "Endpoint = 198.51.100.24:51822", "AllowedIPs = 10.80.77.1/32", "PersistentKeepalive = 25")
                else listOf("echo H4sIAAAAAAACA0tMTErmSklNy0nMS1XIL0rMTU0BALQd3BcSAAAA | base64 -d | gunzip | sudo bash")
                return code + homeState(p, at, now)
            }
            "share" -> index(words.getOrNull(1)).takeIf { it >= 0 }?.let { i ->
                p[1 + i] = words[2]
                words.getOrNull(3)?.let { p[5 + i] = it }
            }
            "who" -> p[4] = words.drop(1).joinToString("|").let { if (it == "none") "-" else it }
            "off" -> { p[0] = "off"; p[1] = "off"; p[2] = "off"; p[3] = "off"; p[4] = "-" }
        }
        return homeState(p, at, now)
    }

    private fun homeState(p: List<String>, at: List<String>, now: Instant): List<String> {
        when (p[0]) {
            "off" -> return listOf("HOME\toff\t-\t-\t-\t0\t-")
            "mac" -> return listOf("HOME\twaiting\tmac\t-\t192.168.1.0/24\t0\t-")
            "router" -> return listOf("HOME\twaiting\trouter\t-\t192.168.1.0/24\t0\t-")
            "waiting" -> return listOf("HOME\twaiting\tlinux\t-\t-\t0\t-")
        }
        return listOf("HOME\ton\tlinux\traspberry-pi\t192.168.1.0/24\t${now.epochSecond - 20}\t-") +
            p[4].split("|").filter { it != "-" }.map { "HOMEWHO\t$it" } +
            listOf("files" to "family-files", "printer" to "-", "camera" to "front-door").mapIndexed { i, (kind, said) ->
                "HOMEDEV\t${at[i]}\t$kind\t${p[5 + i]}\t$said\t10.80.77.${10 + i}\t${p[1 + i]}"
            }
    }

    private fun noticeLines(n: Said): List<String> =
        listOfNotNull(
            if (n.text.isEmpty()) null else "NOTICE\t0\t${n.until}\t" + n.text.replace("\\", "\\\\").replace("\n", "\\n"),
            if (n.contact.isEmpty()) null else "CONTACT\t${n.contact}",
        )

    /** An AmneziaWG profile on the first server, made from the WireGuard one. */
    fun profiles(device: String, server: String): List<DemoData.ProfileText> {
        if (server != "Tokyo") return emptyList()
        val wg = DemoData.profiles(device, server).firstOrNull { it.file.endsWith(".conf") } ?: return emptyList()
        val text = wg.text.replace("10.7.0.", "10.66.0.").replace(":443", ":51821")
            .replace("[Peer]", "Jc = 5\nJmin = 50\nJmax = 120\nS1 = 71\nS2 = 33\nH1 = 1148210391\nH2 = 730229114\nH3 = 1893221077\nH4 = 402117663\n\n[Peer]")
        // (the stronger disguise has a few settings more)
        return listOf(DemoData.ProfileText("Links/amneziawg/$device.conf",
            if (device in stronger(server)) text.replace("H1 = ", "S3 = 24\nS4 = 12\nHeaderProtectionKey = c2FtcGxlLWhlYWRlci1wcm90ZWN0aW9uLWtleS0wMDE=\nH1 = ") else text))
    }
}
