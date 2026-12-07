package local.vpnsync.model

import java.time.Instant

// What the made-up servers answer (demo mode): from DemoData, and everything else
// just succeeds. A few switches are kept while the app runs, so turning them on shows.
// (Used from the main thread only, as the Swift version is.)

object DemoAnswers {
    private val secondPort = mutableMapOf<String, Int>("Frankfurt" to SSHPort.usual)
    private val invites = mutableMapOf<String, MutableMap<String, Instant>>()         // server: device: until
    private val updated = mutableSetOf<String>()
    private val secured = mutableSetOf<String>()
    private var demoFlip = false

    /** Forgets what was switched on while the app ran (for tests, and for leaving the demo). */
    fun reset() {
        secondPort.clear(); secondPort["Frankfurt"] = SSHPort.usual
        invites.clear(); updated.clear(); secured.clear(); demoFlip = false
    }

    /** [now]: the demo's clock (the store's, so a test can fix it). */
    fun run(name: String, command: String, now: Instant = Instant.now()): CommandResult {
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
        if (command.contains("vpn-export-profiles --list")) lines = DemoData.deviceList(name)
        else if (command.contains("vpn-usage report")) lines = DemoData.usage(name, now)
        else if (sub != null) {
            val f = sub
            val device = f.getOrNull(1) ?: ""
            when (f.firstOrNull()) {
                "invite" -> {
                    val hours = swiftDouble(f.last()) ?: 24.0
                    invites.getOrPut(name) { mutableMapOf() }[device] = now.plusSeconds(hours * 3600)
                    lines = listOf(DemoData.setupLink(device, name))
                }
                "uninvite" -> invites[name]?.remove(device)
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

    /** An AmneziaWG profile on the first server, made from the WireGuard one. */
    fun profiles(device: String, server: String): List<DemoData.ProfileText> {
        if (server != "Tokyo") return emptyList()
        val wg = DemoData.profiles(device, server).firstOrNull { it.file.endsWith(".conf") } ?: return emptyList()
        val text = wg.text.replace("10.7.0.", "10.66.0.").replace(":443", ":51821")
            .replace("[Peer]", "Jc = 5\nJmin = 50\nJmax = 120\nS1 = 71\nS2 = 33\nH1 = 1148210391\nH2 = 730229114\nH3 = 1893221077\nH4 = 402117663\n\n[Peer]")
        return listOf(DemoData.ProfileText("Links/amneziawg/$device.conf", text))
    }
}
