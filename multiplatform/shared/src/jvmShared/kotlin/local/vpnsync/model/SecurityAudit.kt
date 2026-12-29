package local.vpnsync.model

import local.vpnsync.tr

// vpn-audit's answer (shared/SecurityAudit.swift): one tab-separated line per check, "AUDIT <ok|warn|fail> <id>
// <message>". The ones the app knows are worded in its own language, from the id and the level, with the figures the
// server gave; anything else is shown as the server put it.

data class AuditFinding(val level: Level, val id: String, val message: String) {
    enum class Level(val raw: String) { ok("ok"), warn("warn"), fail("fail") }

    val isOK: Boolean get() = level == Level.ok

    /** The finding in the app's language. */
    val text: String get() {
        fun first(pattern: String): String? = Regex(pattern).find(message)?.groupValues?.getOrNull(1)
        when (id to level) {
            "ssh_password" to Level.ok -> if (message.contains("disabled")) return tr("SSH password login is off (key only)")
            "ssh_password" to Level.warn -> return tr("SSH password login is on: turn it off so only keys work")
            "ssh_root" to Level.ok -> return first("""\((.+)\)""")?.let { tr("SSH root login is restricted (%@)", it) } ?: tr("SSH root login is restricted")
            "ssh_root" to Level.warn -> return tr("SSH lets root log in with a password")
            "fail2ban" to Level.ok ->
                return first("""\((\d+)""")?.toIntOrNull()?.let { tr("fail2ban is running (%lld SSH addresses banned so far)", it) } ?: tr("fail2ban is running")
            "fail2ban" to Level.warn -> return tr("fail2ban isn't running: add it from Add-ons to block SSH password guessing")
            "auto_updates" to Level.ok -> return tr("Security updates install automatically")
            "auto_updates" to Level.warn -> return tr("Security updates don't install automatically: add Security updates from Add-ons")
            "file_perms" to Level.ok -> return tr("VPN keys, tokens and passwords are readable only by root or the service that needs them")
            "key_age" to Level.warn -> first("""(\d+) days""")?.toIntOrNull()?.let { return tr("VPN keys are %lld days old: consider new keys for older devices", it) }
            "ports" to Level.ok -> first(""": (.+)$""")?.let { return if (it == "none") tr("No public TCP ports are listening") else tr("Public TCP ports listening: %@", it) }
            "reality_port" to Level.ok -> return tr("Reality is on TCP 443")
            "reality_port" to Level.warn ->
                first("""TCP (\d+)""")?.let { return tr("Reality is on TCP %@: on another port than 443 a server's address is blocked more easily", it) }
            "reality_site" to Level.ok -> first("""looks like (.+)$""")?.let { return tr("Reality looks like %@", it) }
            "reality_site" to Level.warn ->
                first("""looks like (\S+):""")?.let { return tr("Reality looks like %@: looking like one of Apple's sites gets a server's address blocked", it) }
            "pocketid" to Level.ok -> return tr("Pocket ID is running")
            "pocketid" to Level.warn -> {
                if (message.contains("isn't running")) return tr("Pocket ID isn't running, and its port is open: start it, or remove it")
                if (message.contains("no passkey")) return tr("Pocket ID's admin still has no passkey: open its one-time sign-in link and add one")
            }
            "mptcp" to Level.ok -> return tr("MPTCP is off in the kernel")
            "mptcp" to Level.warn -> return tr("MPTCP is on in the kernel and no VPN here needs it (CVE-2026-98432)")
        }
        return message
    }
}

object SecurityAudit {
    /** What vpn-audit printed (also after --harden, which prints the audit again): its AUDIT lines, in its order. */
    fun parse(out: String): List<AuditFinding> = out.split("\n").filter { it.isNotEmpty() }.mapNotNull { line ->
        val f = line.split("\t")
        if (f.size < 4 || f[0] != "AUDIT") null
        else AuditFinding(AuditFinding.Level.entries.firstOrNull { it.raw == f[1] } ?: AuditFinding.Level.warn, f[2], f[3])
    }

    /** Findings that aren't ok. */
    fun problems(findings: List<AuditFinding>): Int = findings.count { !it.isOK }

    /** One line for a card: "All 9 checks passed.", "2 checks need a look." */
    fun summary(findings: List<AuditFinding>): String {
        val n = problems(findings)
        if (findings.isEmpty()) return tr("Nothing was checked.")
        if (n == 0) return tr("All %lld checks passed.", findings.size)
        return if (n == 1) tr("1 check needs a look.") else tr("%lld checks need a look.", n)
    }
}
