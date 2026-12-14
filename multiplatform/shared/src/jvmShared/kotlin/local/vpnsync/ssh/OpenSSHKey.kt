package local.vpnsync.ssh

import com.hierynomus.sshj.userauth.keyprovider.OpenSSHKeyV1KeyFile
import java.io.ByteArrayOutputStream
import java.util.Base64
import local.vpnsync.tr
import net.schmizz.sshj.common.Buffer
import net.schmizz.sshj.common.KeyType
import net.schmizz.sshj.userauth.keyprovider.KeyProvider

/** Why a private key can't be used. */
sealed class SSHKeyError : Exception() {
    object NotOpenSSH : SSHKeyError() {
        override val message: String get() = tr("This key's format can't be read. Use an OpenSSH, PEM (.pem) or PuTTY (.ppk) key.")
    }
    object Encrypted : SSHKeyError() {
        override val message: String get() = tr("The key has a passphrase; use a key without one.")
    }
    /** A key type other than Ed25519, ECDSA or RSA (DSA, a security key…). */
    class Unsupported(val type: String) : SSHKeyError() {
        override val message: String get() = tr("This kind of key isn't supported (%@). Use an Ed25519, ECDSA or RSA key.", type)
    }
    object Malformed : SSHKeyError() {
        override val message: String get() = tr("The key file is damaged.")
    }
}

/**
 * An unencrypted private key, Ed25519, ECDSA or RSA: OpenSSH's own format ("-----BEGIN OPENSSH PRIVATE KEY-----",
 * what ssh-keygen writes), and also PEM ("BEGIN RSA PRIVATE KEY", Lightsail's .pem; "BEGIN EC PRIVATE KEY"; PKCS#8
 * "BEGIN PRIVATE KEY") and PuTTY's .ppk, which Windows users often have. A key with a passphrase, another type or
 * another format is reported, not guessed at. The checks are the Apple apps' (shared/OpenSSHKey.swift), for each of the three types; the private key also has
 * to sign something its public key verifies.
 */
class OpenSSHKey private constructor(
    /** "ssh-ed25519", "ecdsa-sha2-nistp256" (384, 521) or "ssh-rsa". */
    val type: String,
    private val publicBlob: ByteArray,
    private val pem: String,
    private val format: Format = Format.OpenSSH,
) {
    private enum class Format { OpenSSH, PEM, PuTTY }

    /** "ssh-ed25519 AAAA…", for authorized_keys. */
    val publicKeyLine: String get() = "$type ${Base64.getEncoder().encodeToString(publicBlob)}"

    /** "SHA256:…" of the public key. */
    val fingerprint: String get() = HostKey.fingerprint(publicBlob)

    /** The key for sshj's login. */
    internal fun keyProvider(): KeyProvider = when (format) {
        Format.OpenSSH -> OpenSSHKeyV1KeyFile().apply { init(pem, null, null) }
        Format.PEM -> net.schmizz.sshj.userauth.keyprovider.PKCS8KeyFile().apply { init(pem, null) }
        Format.PuTTY -> net.schmizz.sshj.userauth.keyprovider.PuTTYKeyFile().apply { init(pem, null) }
    }

    /**
     * The key in OpenSSH's own format, which is the only one the iPhone app reads, and only for Ed25519 (its only type):
     * a PuTTY Ed25519 key is written again, the same key (the app reads no PEM Ed25519). Null for RSA and ECDSA, which it can't take.
     */
    fun toOpenSSH(): String? {
        if (type != "ssh-ed25519") return null
        if (format == Format.OpenSSH) return pem
        SSHSetup.ensure()
        val seed = ed25519Seed(keyProvider().private.encoded)
        val pk = publicBlob.takeLast(32).toByteArray()
        val check = java.security.SecureRandom().nextInt()
        val priv = Blob().u32(check).u32(check).string(type.toByteArray()).string(pk).string(seed + pk).string(ByteArray(0))
        val padded = priv.bytes().let { b -> b + ByteArray((8 - b.size % 8) % 8) { (it + 1).toByte() } }
        val file = Blob().raw("openssh-key-v1".toByteArray() + 0).string("none".toByteArray()).string("none".toByteArray())
            .string(ByteArray(0)).u32(1).string(publicBlob).string(padded).bytes()
        seed.fill(0)
        val body = Base64.getEncoder().encodeToString(file).chunked(70)
        return (listOf("-----BEGIN OPENSSH PRIVATE KEY-----") + body + "-----END OPENSSH PRIVATE KEY-----").joinToString("\n", postfix = "\n")
    }

    /** Never the key itself. */
    override fun toString(): String = "OpenSSHKey($type $fingerprint)"

    companion object {
        val supportedTypes = setOf("ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521", "ssh-rsa")

        fun parse(text: String): OpenSSHKey {
            val lines = text.split("\r\n", "\n", "\r").map { it.trim(' ', '\t') }
            val begin = lines.indexOf("-----BEGIN OPENSSH PRIVATE KEY-----")
            if (begin < 0) {
                if (lines.any { it.startsWith("PuTTY-User-Key-File-") }) return other(lines, Format.PuTTY)
                if (lines.any { it in pemHeaders }) return other(lines, Format.PEM)
                throw SSHKeyError.NotOpenSSH
            }
            val endOffset = lines.subList(begin + 1, lines.size).indexOf("-----END OPENSSH PRIVATE KEY-----")
            if (endOffset < 0) throw SSHKeyError.NotOpenSSH
            val bodyLines = lines.subList(begin + 1, begin + 1 + endOffset)
            val body = bodyLines.joinToString("")
            val data = try { Base64.getDecoder().decode(body) } catch (_: IllegalArgumentException) { throw SSHKeyError.NotOpenSSH }
            val r = Reader(data)
            val magic = "openssh-key-v1".toByteArray() + 0
            if (!r.bytes(magic.size).contentEquals(magic)) throw SSHKeyError.NotOpenSSH
            val cipher = r.string()
            val kdf = r.string()
            r.data()                                            // kdf options
            if (cipher != "none" || kdf != "none") throw SSHKeyError.Encrypted
            if (r.uint32() != 1L) throw SSHKeyError.Malformed
            val outerPublic = r.data()                          // public key blob
            val p = Reader(r.data())                            // private section
            if (p.uint32() != p.uint32()) throw SSHKeyError.Malformed     // check ints
            val type = p.string()
            if (type !in supportedTypes) throw SSHKeyError.Unsupported(type)
            // the public part of the private section, as a public key blob
            val pub = Blob().string(type.toByteArray())
            when {
                type == "ssh-ed25519" -> {
                    val pk = p.data()                           // public key (32)
                    val secret = p.data()                       // seed (32) + public key (32)
                    if (pk.size != 32 || secret.size != 64 || !secret.copyOfRange(32, 64).contentEquals(pk)) throw SSHKeyError.Malformed
                    secret.fill(0)
                    pub.string(pk)
                }
                type.startsWith("ecdsa-sha2-") -> {
                    val curve = p.data()                        // nistp256…
                    val q = p.data()                            // the public point
                    p.data()                                    // the private scalar
                    if (curve.decodeToString() != type.removePrefix("ecdsa-sha2-")) throw SSHKeyError.Malformed
                    pub.string(curve).string(q)
                }
                else -> {                                       // ssh-rsa: n, e, d, iqmp, p, q
                    val n = p.data()
                    val e = p.data()
                    repeat(4) { p.data() }
                    pub.string(e).string(n)
                }
            }
            p.data()                                            // comment
            if (!pub.bytes().contentEquals(outerPublic)) throw SSHKeyError.Malformed
            data.fill(0)
            // sshj reads it again, as ssh-keygen writes it
            val clean = (listOf("-----BEGIN OPENSSH PRIVATE KEY-----") + bodyLines.filter { it.isNotEmpty() } +
                "-----END OPENSSH PRIVATE KEY-----").joinToString("\n", postfix = "\n")
            val key = OpenSSHKey(type, outerPublic, clean)
            if (!key.signs()) throw SSHKeyError.Malformed
            return key
        }

        /**
         * The 32-byte seed in an Ed25519 PKCS#8 key: PrivateKeyInfo { version, algorithm, OCTET STRING { OCTET STRING seed }, ...}.
         * A version 2 key has the public key after that, so the end of the encoding is not the seed.
         */
        internal fun ed25519Seed(pkcs8: ByteArray): ByteArray {
            var i = 0
            fun tlv(expect: Int): Pair<Int, Int> {                  // (start, end) of the content of the next element
                if (i + 2 > pkcs8.size || (pkcs8[i].toInt() and 0xff) != expect) throw SSHKeyError.Malformed
                var n = pkcs8[i + 1].toInt() and 0xff
                i += 2
                if (n >= 0x80) {
                    val k = n and 0x7f
                    if (k !in 1..3 || i + k > pkcs8.size) throw SSHKeyError.Malformed
                    n = 0; repeat(k) { n = (n shl 8) or (pkcs8[i++].toInt() and 0xff) }
                }
                if (n < 0 || i + n > pkcs8.size) throw SSHKeyError.Malformed
                return i to i + n
            }
            tlv(0x30)                                                // the key (its content follows)
            val version = tlv(0x02); i = version.second
            val algorithm = tlv(0x30); i = algorithm.second
            tlv(0x04)                                                // the private key field
            val seed = tlv(0x04)
            if (seed.second - seed.first != 32) throw SSHKeyError.Malformed
            return pkcs8.copyOfRange(seed.first, seed.second)
        }

        private val pemHeaders = setOf("-----BEGIN RSA PRIVATE KEY-----", "-----BEGIN EC PRIVATE KEY-----", "-----BEGIN PRIVATE KEY-----")

        /** A PEM or PuTTY key: sshj reads it, and it must be a type the app takes, without a passphrase, and sign. */
        private fun other(lines: List<String>, format: Format): OpenSSHKey {
            val clean: String
            if (format == Format.PEM) {
                val begin = lines.indexOfFirst { it in pemHeaders }
                val end = lines.subList(begin, lines.size).indexOfFirst { it.startsWith("-----END ") }
                if (end < 0) throw SSHKeyError.NotOpenSSH
                val block = lines.subList(begin, begin + end + 1).filter { it.isNotEmpty() }
                if (block.any { it.startsWith("Proc-Type:") && "ENCRYPTED" in it }) throw SSHKeyError.Encrypted
                clean = block.joinToString("\n", postfix = "\n")
            } else {
                val enc = lines.firstOrNull { it.startsWith("Encryption:") }?.substringAfter(":")?.trim()
                if (enc != null && enc != "none") throw SSHKeyError.Encrypted
                clean = lines.dropWhile { !it.startsWith("PuTTY-User-Key-File-") }.joinToString("\n", postfix = "\n")
            }
            SSHSetup.ensure()
            val public = try {
                val provider = if (format == Format.PEM) net.schmizz.sshj.userauth.keyprovider.PKCS8KeyFile().apply { init(clean, null) }
                               else net.schmizz.sshj.userauth.keyprovider.PuTTYKeyFile().apply { init(clean, null) }
                provider.public
            } catch (_: Exception) { throw SSHKeyError.Malformed }
            val type = KeyType.fromKey(public).toString()
            if (type !in supportedTypes) throw SSHKeyError.Unsupported(type)
            val blob = Buffer.PlainBuffer().putPublicKey(public).compactData
            val key = OpenSSHKey(type, blob, clean, format)
            if (!key.signs()) throw SSHKeyError.Malformed
            return key
        }
    }

    /** The private key signs, and the public key verifies it: they're one key pair, and sshj can use it. */
    private fun signs(): Boolean = try {
        SSHSetup.ensure()
        val provider = keyProvider()
        val public = provider.public
        if (!Buffer.PlainBuffer().putPublicKey(public).compactData.contentEquals(publicBlob)) false
        else {
            val name = when (KeyType.fromKey(public)) {
                KeyType.RSA -> "rsa-sha2-256"
                else -> type
            }
            val algorithm = SSHSetup.config.keyAlgorithms.first { it.name == name }.create()
            val message = "vpn-sync key check".toByteArray()
            val signer = algorithm.newSignature()
            signer.initSign(provider.private)
            signer.update(message)
            val signature = Buffer.PlainBuffer().putString(signer.signatureName).putBytes(signer.encode(signer.sign())).compactData
            val verifier = algorithm.newSignature()
            verifier.initVerify(public)
            verifier.update(message)
            verifier.verify(signature)
        }
    } catch (_: Exception) { false }

    private class Reader(private val d: ByteArray) {
        private var i = 0
        fun bytes(n: Int): ByteArray {
            if (n < 0 || i + n > d.size || i + n < 0) throw SSHKeyError.Malformed
            return d.copyOfRange(i, i + n).also { i += n }
        }
        fun uint32(): Long = bytes(4).fold(0L) { acc, b -> (acc shl 8) or (b.toLong() and 0xff) }
        fun data(): ByteArray {
            val n = uint32()
            if (n > Int.MAX_VALUE) throw SSHKeyError.Malformed
            return bytes(n.toInt())
        }
        fun string(): String = data().decodeToString()
    }

    private class Blob {
        private val out = ByteArrayOutputStream()
        fun u32(n: Int): Blob {
            out.write(byteArrayOf((n ushr 24).toByte(), (n ushr 16).toByte(), (n ushr 8).toByte(), n.toByte()))
            return this
        }
        fun raw(b: ByteArray): Blob { out.write(b); return this }
        fun string(b: ByteArray): Blob = u32(b.size).raw(b)
        fun bytes(): ByteArray = out.toByteArray()
    }
}
