package local.vpnsync.model

import java.math.BigInteger

/**
 * Is a newer VPN Sync out (app/NewVersion.swift's VersionCheck): what a release's tag may say, how it compares with
 * this app's version, and the release's page, built here from the number and never taken from the answer.
 */
object VersionCheck {
    const val releases = "https://github.com/HenryCooper86/vpn-sync/releases"
    const val latestURL = "https://api.github.com/repos/HenryCooper86/vpn-sync/releases/latest"

    private val shape = Regex("""v?[0-9]+(\.[0-9]+){1,3}""")
    /** No release number is anywhere near this long; a longer text isn't looked at. */
    private const val longest = 32

    /** "v1.12.0" or "1.12.0" gives "1.12.0"; anything else (another text, a long one) gives null. */
    fun number(tag: String?): String? {
        if (tag == null || tag.length > longest || !shape.matches(tag)) return null
        return tag.removePrefix("v")
    }

    /** The number as a list of whole numbers (a missing one counts as 0); null when it isn't a number. */
    private fun parts(v: String): List<BigInteger>? = number(v)?.split(".")?.map { BigInteger(it) }

    /** [v] is newer than [mine] as numbers, so 1.10 is newer than 1.9; false when either isn't a number. */
    fun isNewer(v: String?, mine: String): Boolean {
        val a = parts(v ?: return false) ?: return false
        val b = parts(mine) ?: return false
        for (i in 0 until maxOf(a.size, b.size)) {
            val c = a.getOrElse(i) { BigInteger.ZERO }.compareTo(b.getOrElse(i) { BigInteger.ZERO })
            if (c != 0) return c > 0
        }
        return false
    }

    /** The release's page, made here from its number. */
    fun page(v: String): String? = number(v)?.let { "$releases/tag/v$it" }
}
