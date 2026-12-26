package local.vpnsync.model

import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.zip.Inflater
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec
import local.vpnsync.tr

// Seals a server's backup with a passphrase into the file `vpn-sync backup` makes (ios/VPNSyncPhone/Model/BackupSeal.swift,
// the format is in shared/BackupFile.swift): javax.crypto for the keys and AES, java.util.zip to look inside the tar.gz.
// No file is made that can't be opened again with the same passphrase.
//
//   "VPNSYNC-BACKUP 1\n" · salt (16 bytes) · what `openssl enc -e -aes-256-ctr -pbkdf2 -md sha256` makes of the tar.gz
//   ("Salted__", 8 bytes of salt, the data) · HMAC-SHA256 of all that before it
//   k = PBKDF2-HMAC-SHA256(passphrase in UTF-8, salt, 600000 rounds, 64 bytes); openssl's password is k[0..32] as 64 hex
//   characters, the HMAC's key is k[32..64]. Nothing is decrypted before the HMAC is right.

object BackupSeal {
    sealed class Failure(private val key: String) : Exception() {
        object NotWhole : Failure("The server did not send a whole backup.")
        object NotABackup : Failure("That is not a VPN Sync backup.")
        object WrongPassphrase : Failure("Wrong passphrase, or the file was changed or damaged.")
        object Crypto : Failure("The backup couldn't be encrypted here.")
        /** (said when asked, not when made: the language may change) */
        override val message: String get() = tr(key)
    }

    private val random = SecureRandom()
    private val mark = "Salted__".encodeToByteArray()

    /** [tarGz] sealed with [passphrase]. Throws when what the server sent isn't a whole backup. [salt]: only for tests. */
    fun seal(tarGz: ByteArray, passphrase: String, salt: ByteArray? = null): ByteArray {
        if (!isWholeBackup(tarGz)) throw Failure.NotWhole
        return sealed(BackupFile.magic, BackupFile.rounds, tarGz, passphrase, salt)
    }

    /** [data] in this format under another first line ([magic]) and with [rounds] of its own (tv/TvSeal.kt). */
    internal fun sealed(magic: ByteArray, rounds: Int, data: ByteArray, passphrase: String, salt: ByteArray? = null): ByteArray {
        val salt = salt ?: random(16)
        val (password, macKey) = keys(passphrase, salt, rounds)
        val body = magic + salt + openssl(true, password, data)
        return body + hmac(macKey, body)
    }

    /** The tar.gz in a sealed file; throws when the passphrase is wrong or the file isn't whole. */
    fun open(file: ByteArray, passphrase: String): ByteArray {
        val out = opened(BackupFile.magic, BackupFile.rounds, file, passphrase)
        if (!isWholeBackup(out)) throw Failure.NotWhole
        return out
    }

    /** What [sealed] sealed. */
    internal fun opened(magic: ByteArray, rounds: Int, file: ByteArray, passphrase: String): ByteArray {
        val n = magic.size
        if (file.size < n + 48 || !file.copyOfRange(0, n).contentEquals(magic)) throw Failure.NotABackup
        val body = file.copyOfRange(0, file.size - 32)
        val tag = file.copyOfRange(file.size - 32, file.size)
        val (password, macKey) = keys(passphrase, body.copyOfRange(n, n + 16), rounds)
        if (!MessageDigest.isEqual(hmac(macKey, body), tag)) throw Failure.WrongPassphrase
        return openssl(false, password, body.copyOfRange(n + 16, body.size))
    }

    // MARK: the keys, the cipher

    private fun keys(passphrase: String, salt: ByteArray, rounds: Int): Pair<ByteArray, ByteArray> {
        val k = pbkdf2(passphrase.toCharArray(), salt, rounds, 64)
        val hex = k.copyOfRange(0, 32).joinToString("") { "%02x".format(it) }
        return hex.encodeToByteArray() to k.copyOfRange(32, 64)
    }

    private fun pbkdf2(password: CharArray, salt: ByteArray, rounds: Int, bytes: Int): ByteArray {
        val spec = PBEKeySpec(password, salt, rounds, bytes * 8)
        try {
            // (Java's and Android's PBKDF2 take the characters as UTF-8)
            return SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
        } catch (_: Exception) {
            throw Failure.Crypto
        } finally {
            spec.clearPassword()
        }
    }

    /**
     * What `openssl enc -aes-256-ctr -pbkdf2 -md sha256 -pass …` makes and reads: "Salted__", 8 bytes of salt, the data; the
     * key and the counter's start come from 10000 rounds of PBKDF2 over the password and that salt.
     */
    private fun openssl(encrypt: Boolean, password: ByteArray, data: ByteArray): ByteArray {
        val salt: ByteArray
        val input: ByteArray
        if (encrypt) { salt = random(8); input = data }
        else {
            if (data.size < 16 || !data.copyOfRange(0, 8).contentEquals(mark)) throw Failure.WrongPassphrase
            salt = data.copyOfRange(8, 16); input = data.copyOfRange(16, data.size)
        }
        val kv = pbkdf2(String(password, Charsets.ISO_8859_1).toCharArray(), salt, 10_000, 48)
        try {
            val c = Cipher.getInstance("AES/CTR/NoPadding")
            c.init(Cipher.ENCRYPT_MODE, SecretKeySpec(kv, 0, 32, "AES"), IvParameterSpec(kv, 32, 16))
            val text = c.doFinal(input)
            return if (encrypt) mark + salt + text else text
        } catch (e: Failure) {
            throw e
        } catch (_: Exception) {
            throw Failure.Crypto
        }
    }

    private fun hmac(key: ByteArray, data: ByteArray): ByteArray = try {
        Mac.getInstance("HmacSHA256").run { init(SecretKeySpec(key, "HmacSHA256")); doFinal(data) }
    } catch (_: Exception) { throw Failure.Crypto }

    private fun random(n: Int): ByteArray = ByteArray(n).also { random.nextBytes(it) }

    // MARK: is it a backup

    /**
     * A whole tar.gz whose first file is "manifest" (what the command checks before it seals, and after it opens): the gzip is
     * read to its end and the tar's headers are checked, so a cut-off or damaged answer isn't sealed.
     */
    fun isWholeBackup(gz: ByteArray): Boolean {
        val tar = gunzip(gz) ?: return false
        if (tar.size < 512) return false
        var at = 0
        var first = true
        while (at + 512 <= tar.size) {
            var zero = true
            for (i in at until at + 512) if (tar[i].toInt() != 0) { zero = false; break }
            if (zero) return !first
            // the header's checksum is the sum of its bytes with the checksum's own 8 counted as spaces
            var sum = 0
            for (i in 0 until 512) sum += if (i in 148 until 156) 32 else tar[at + i].toInt() and 0xff
            val stored = octal(tar, at + 148, 8) ?: return false
            if (stored != sum.toLong()) return false
            if (first) {
                var end = at
                while (end < at + 100 && tar[end].toInt() != 0) end++
                if (String(tar, at, end - at, Charsets.UTF_8) != "manifest") return false
                first = false
            }
            val size = octal(tar, at + 124, 12) ?: return false
            if (size < 0 || size > tar.size) return false
            at += 512 + ((size + 511) / 512 * 512).toInt()
        }
        return false
    }

    private fun octal(b: ByteArray, from: Int, count: Int): Long? {
        var end = from
        while (end < from + count && b[end].toInt() != 0) end++
        return String(b, from, end - from, Charsets.ISO_8859_1).trim().toLongOrNull(8)
    }

    /** The gzip's data, or null when it's cut off, doesn't end where its trailer says, or its trailer is wrong. */
    private fun gunzip(gz: ByteArray): ByteArray? {
        val b = gz
        if (b.size <= 18 || b[0] != 0x1f.toByte() || b[1] != 0x8b.toByte() || b[2].toInt() != 8) return null
        var at = 10
        val flags = b[3].toInt()
        if (flags and 4 != 0) {
            if (at + 2 > b.size) return null
            at += 2 + (b[at].toInt() and 0xff) + ((b[at + 1].toInt() and 0xff) shl 8)
        }
        for (bit in intArrayOf(8, 16)) if (flags and bit != 0) {
            while (at < b.size && b[at].toInt() != 0) at++
            at++
        }
        if (flags and 2 != 0) at += 2
        if (at >= b.size - 8) return null
        val size = (0 until 4).fold(0L) { a, i -> a or ((b[b.size - 4 + i].toLong() and 0xff) shl (8 * i)) }
        val crc = (0 until 4).fold(0L) { a, i -> a or ((b[b.size - 8 + i].toLong() and 0xff) shl (8 * i)) }
        val inflater = Inflater(true)
        try {
            inflater.setInput(b, at, b.size - 8 - at)
            val out = ByteArrayOutputStream()
            val buf = ByteArray(65536)
            while (!inflater.finished()) {
                val n = inflater.inflate(buf)
                if (n == 0 && (inflater.needsInput() || inflater.needsDictionary())) return null
                out.write(buf, 0, n)
                if (out.size() > 1 shl 29) return null
            }
            if (inflater.remaining != 0) return null
            val data = out.toByteArray()
            if (data.size.toLong() and 0xffff_ffffL != size) return null
            val c = java.util.zip.CRC32().apply { update(data) }
            return if (c.value == crc) data else null
        } catch (_: java.util.zip.DataFormatException) {
            return null
        } finally {
            inflater.end()
        }
    }
}
