package local.vpnsync.model

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import local.vpnsync.tr

// A backup made on the phone is the file `vpn-sync backup` makes (the format is in shared/BackupFile.swift and
// BackupSeal.kt), so the command and the Mac restore it. What's the same everywhere: the passphrase's rules and the
// file's name.

object BackupFile {
    val magic: ByteArray = "VPNSYNC-BACKUP 1\n".encodeToByteArray()
    const val rounds = 600_000
    /** What the command asks of a new passphrase. */
    const val shortest = 10

    enum class Problem { empty, short, differ }

    /** Why a new passphrase typed twice can't be used, or null. Characters are counted as the command counts them (code points). */
    fun problem(pass: String, again: String): Problem? {
        if (pass.isEmpty()) return Problem.empty
        if (pass.codePointCount(0, pass.length) < shortest) return Problem.short
        return if (pass == again) null else Problem.differ
    }

    fun words(p: Problem): String = when (p) {
        Problem.empty -> tr("Type a passphrase.")
        Problem.short -> tr("Use a passphrase of at least %lld characters.", shortest)
        Problem.differ -> tr("The two passphrases differ.")
    }

    /** The file's name, as the Mac and `vpn-sync backups` name theirs ("VPNSync-Tokyo-2026-12-16-1210.vpnbackup", local time). */
    fun fileName(server: String, at: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()): String =
        "VPNSync-$server-" + DateTimeFormatter.ofPattern("yyyy-MM-dd-HHmm", Locale.ROOT).withZone(zone).format(at) + ".vpnbackup"

    /** [fileName] as one plain file name: nothing in it can walk out of the folder it's written to. */
    fun safeFileName(server: String, at: Instant = Instant.now(), zone: ZoneId = ZoneId.systemDefault()): String =
        fileName(server, at, zone).map { if (it.isISOControl() || it in "/\\:*?\"<>|") '_' else it }.joinToString("")
}
