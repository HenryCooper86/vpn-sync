package local.vpnsync.model

import java.io.File
import local.vpnsync.tr

// A device's profile files as they come from the server (a plain tar), and where each is kept.

data class ProfileFile(
    val url: File,
    /** the add-on a Links/<add-on>/… file belongs to */
    val addon: String? = null,
    /** An AmneziaWG profile for the stronger disguise, which only newer apps can read. */
    val stronger: Boolean = false,
    /** One of its version 2, which networks have learned to block. */
    val old: Boolean = false,
) {
    val id: File get() = url
    val name: String get() = url.name
    private val pathExtension: String get() = url.name.substringAfterLast('.', "")
    /** "WireGuard", "OpenVPN", "Hysteria2 link"… */
    val label: String get() = when (pathExtension) {
        "conf" -> addon?.let { portLabel(it) } ?: "WireGuard"
        "ovpn" -> "OpenVPN"
        "txt" -> addon?.let { tr("%@ link", portLabel(it)) } ?: tr("VLESS + Reality link")
        else -> pathExtension
    }
    /** The name of the icon the Apple apps use for it. */
    val symbol: String get() = when (pathExtension) {
        "conf" -> "bolt.horizontal.circle"
        "ovpn" -> "lock.shield"
        "txt" -> "link"
        else -> "doc"
    }

    companion object {
        /** The file name part of a path, as NSString.lastPathComponent says it. */
        private fun lastPathComponent(path: String): String {
            val p = path.trimEnd('/')
            if (p.isEmpty()) return if (path.isEmpty()) "" else "/"
            return p.substringAfterLast('/')
        }

        /** A tar entry's place: where it goes. */
        data class Place(val addon: String?, val file: String)

        /** Where a tar entry goes: Links/<name>.txt files are kept apart per add-on (they share the device's name). */
        fun place(path: String): Place {
            val parts = path.split("/").filter { it.isNotEmpty() }
            val addon = if (parts.size >= 3 && parts[parts.size - 3] == "Links") parts[parts.size - 2] else null
            val raw = addon?.let { "$it-${parts.last()}" } ?: lastPathComponent(path)
            val file = if (raw.isEmpty() || raw == "." || raw == ".." || !safeName(raw) || (addon != null && !safeName(addon))) "" else raw
            return Place(addon, file)
        }

        /**
         * A name that is one file in the folder on every system: no separator of any of them (Windows takes `\` and
         * a drive's `:` too), no control characters, not starting with a dot. What the server sends is otherwise
         * trusted no further than this.
         */
        fun safeName(n: String): Boolean =
            n.isNotEmpty() && n.length <= 200 && !n.startsWith(".") && n.none { it == '/' || it == '\\' || it == ':' || it < ' ' || it == '\u007f' }

        /** WireGuard, OpenVPN, the add-ons' profiles (AmneziaWG), then the links */
        fun sorted(files: List<ProfileFile>): List<ProfileFile> {
            fun rank(f: ProfileFile): Int =
                listOf("conf", "ovpn", "", "txt").indexOf(if (f.addon != null && f.pathExtension == "conf") "" else f.pathExtension).let { if (it < 0) 9 else it }
            return files.sortedBy { rank(it) }
        }
    }
}

object Tar {
    /** Minimal tar reader (ustar and GNU long names): regular files only. */
    fun read(d: ByteArray): List<Pair<String, ByteArray>> {
        val out = mutableListOf<Pair<String, ByteArray>>()
        var i = 0
        var longName: String? = null
        fun field(off: Int, len: Int): String {
            val b = d.copyOfRange(i + off, i + off + len)
            val n = b.indexOf(0).let { if (it < 0) b.size else it }
            return b.copyOfRange(0, n).decodeToString()
        }
        while (i + 512 <= d.size) {
            if ((i until i + 512).all { d[it] == 0.toByte() }) break
            var name = field(0, 100)
            val prefix = field(345, 155)
            if (prefix.isNotEmpty() && field(257, 5) == "ustar") name = "$prefix/$name"
            val size = (field(124, 12).trim { it == ' ' || it == '\t' }.toLongOrNull(8) ?: 0).let { if (it > Int.MAX_VALUE) -1 else it.toInt() }
            val type = d[i + 156].toInt()
            if (size < 0) throw StoreError.Failed(tr("The profiles came back incomplete."))
            val start = i + 512
            val end = start + size
            if (end < start || end > d.size) throw StoreError.Failed(tr("The profiles came back incomplete."))
            val body = d.copyOfRange(start, end)
            when (type) {
                'L'.code -> {
                    val n = body.indexOf(0).let { if (it < 0) body.size else it }
                    longName = body.copyOfRange(0, n).decodeToString()
                }
                '0'.code, 0 -> { out.add(Pair(longName ?: name, body)); longName = null }
                else -> longName = null      // directories, pax headers
            }
            i = start + ((size + 511) / 512) * 512
        }
        return out
    }
}
