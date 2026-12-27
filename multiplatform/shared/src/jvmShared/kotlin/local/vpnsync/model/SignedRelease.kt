package local.vpnsync.model

import java.security.MessageDigest
import java.util.Base64
import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer

/**
 * What an update is checked against (docs/updates.md, shared/SignedRelease.swift): a release's SHA256SUMS, signed with
 * VPN Sync's Ed25519 key, and the one line in it for this app's file. Nothing from GitHub is trusted but what that key
 * signed. (BouncyCastle's Ed25519: Android has its own only from Android 13.)
 */
object SignedRelease {
    /**
     * The public keys an update may be signed with, in base64: packaging/update-keys.txt has the same list (a test
     * checks it). A new key goes here a release before the old one goes.
     */
    val trustedKeys: List<String> = listOf(
        "EI2XYyDtAK6uvdfw3Wmu74yad9IXHRRuaCQ308ovv+w=",
    )

    /** What the key signs: this line, then SHA256SUMS as it is (so its signatures can't stand for anything else). */
    const val prefix = "vpn-sync release\n"

    /** The most each file may be: the list, its signature, and the app's own file. */
    const val maxSums = 64 * 1024
    const val maxSig = 1024
    const val maxDownload = 300L * 1024 * 1024

    private const val downloads = "https://github.com/HenryCooper86/vpn-sync/releases/download"

    /** A file's name as the release workflow gives them ("VPN-Sync-1.15.0-linux-x64.deb"). */
    private val fileName = Regex("""[A-Za-z0-9][A-Za-z0-9._+-]{0,127}""")

    /** A file of release [version], made here from the number and the name, never taken from an answer. */
    fun url(version: String, name: String): String? {
        val v = VersionCheck.number(version) ?: return null
        if (!fileName.matches(name)) return null
        return "$downloads/v$v/$name"
    }

    /** Whether [sig] (SHA256SUMS.sig as downloaded) is a good signature over [sums] by one of [keys]. */
    fun verify(sums: ByteArray, sig: ByteArray, keys: List<String> = trustedKeys): Boolean {
        if (sums.size > maxSums || sig.isEmpty() || sig.size > maxSig) return false
        // one line of base64, with or without its newline
        val text = sig.decodeToString().let { if (it.endsWith("\n")) it.dropLast(1) else it }
        val signature = try { Base64.getDecoder().decode(text) } catch (_: IllegalArgumentException) { return false }
        if (signature.size != 64) return false
        val message = prefix.toByteArray() + sums
        return keys.any { k ->
            val raw = try { Base64.getDecoder().decode(k) } catch (_: IllegalArgumentException) { null }
            if (raw == null || raw.size != 32) return@any false
            try {
                val v = Ed25519Signer()
                v.init(false, Ed25519PublicKeyParameters(raw, 0))
                v.update(message, 0, message.size)
                v.verifySignature(signature)
            } catch (_: Exception) { false }
        }
    }

    private val line = Regex("""([0-9a-f]{64})  ([^\s/\\]+)""")

    /**
     * The SHA-256 of [name] in [sums]: there has to be exactly one line for it, and every line has to be
     * `<64 lowercase hex>  <name>` (what sha256sum writes); anything else gives null.
     */
    fun sha256Of(sums: ByteArray, name: String): String? {
        if (sums.isEmpty() || sums.size > maxSums) return null
        val text = sums.decodeToString()
        if (!text.endsWith("\n")) return null
        var found: String? = null
        var count = 0
        for (l in text.dropLast(1).split("\n")) {
            val m = line.matchEntire(l) ?: return null
            if (m.groupValues[2] == name) { found = m.groupValues[1]; count++ }
        }
        return if (count == 1) found else null
    }

    /** Why an update can't go on. */
    enum class Refused {
        /** Not signed by one of the keys, or the signature isn't one. */
        Unsigned,
        /** Signed, but there isn't exactly one good line for this app's file. */
        NotListed,
        /** Not newer than this app (an old release can't be put back over a newer one). */
        NotNewer,
    }

    /** The signed SHA-256 of this app's file [name] in release [version], or why there is none. */
    sealed class Checked {
        data class Good(val sha256: String) : Checked()
        data class Bad(val why: Refused) : Checked()
    }

    /**
     * Checks a release's [sums] and [sig] for this app (version [mine]): newer, signed by one of [keys], and with one
     * line for [name]. The order is the design's: a release that isn't newer is never looked at.
     */
    fun check(sums: ByteArray, sig: ByteArray, version: String, mine: String, name: String, keys: List<String> = trustedKeys): Checked {
        if (!VersionCheck.isNewer(version, mine)) return Checked.Bad(Refused.NotNewer)
        if (!verify(sums, sig, keys)) return Checked.Bad(Refused.Unsigned)
        // (the file's name has the version in it: a line for another version's file doesn't count)
        val v = VersionCheck.number(version) ?: return Checked.Bad(Refused.NotNewer)
        if (!name.startsWith("VPN-Sync-$v.") && !name.startsWith("VPN-Sync-$v-")) return Checked.Bad(Refused.NotListed)
        return sha256Of(sums, name)?.let { Checked.Good(it) } ?: Checked.Bad(Refused.NotListed)
    }

    /** The release's file for an app on [os] ("android", "android-tv", "windows", "linux") and [arch] ("x64", "arm64"), or null. */
    fun fileFor(version: String, os: String, arch: String?, linuxKind: String? = null): String? {
        val v = VersionCheck.number(version) ?: return null
        return when (os) {
            "android" -> "VPN-Sync-$v.apk"
            "android-tv" -> "VPN-Sync-$v-android-tv.apk"
            "windows" -> if (arch == "x64") "VPN-Sync-$v-windows-x64.msi" else null
            "linux" -> if (arch in setOf("x64", "arm64") && linuxKind in setOf("deb", "rpm", "tar.gz")) "VPN-Sync-$v-linux-$arch.$linuxKind" else null
            else -> null
        }
    }

    /** "x64" or "arm64" for Java's os.arch, else null. */
    fun arch(osArch: String = System.getProperty("os.arch").orEmpty()): String? = when (osArch.lowercase()) {
        "amd64", "x86_64" -> "x64"
        "aarch64", "arm64" -> "arm64"
        else -> null
    }

    /** A file's SHA-256 in lowercase hex. */
    fun sha256(file: java.io.File): String {
        val md = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                md.update(buf, 0, n)
            }
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }
}
