package local.vpnsync.ssh

import java.io.ByteArrayOutputStream
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Test keys made with ssh-keygen for these tests only (resources/keys), and keys made wrong on purpose. */
class KeysTest {
    private fun res(name: String): String = javaClass.getResource("/keys/$name")!!.readText()
    private val types = mapOf("ed25519" to "ssh-ed25519", "ecdsa256" to "ecdsa-sha2-nistp256", "ecdsa384" to "ecdsa-sha2-nistp384",
        "ecdsa521" to "ecdsa-sha2-nistp521", "rsa" to "ssh-rsa")

    @Test fun readsEd25519EcdsaAndRsa() {
        for ((file, type) in types) {
            val k = OpenSSHKey.parse(res(file))
            assertEquals(type, k.type, file)
            val pub = res("$file.pub").trim().split(" ")
            assertEquals("${pub[0]} ${pub[1]}", k.publicKeyLine, file)
            assertEquals(res("$file.fp").trim(), k.fingerprint, file)
            assertTrue(k.toString().contains("SHA256:") && !k.toString().contains("PRIVATE"), file)
        }
    }

    @Test fun windowsLineEndingsAndIndentation() {
        val k = OpenSSHKey.parse(res("ed25519").lines().joinToString("\r\n") { "  $it\t" })
        assertEquals("ssh-ed25519", k.type)
    }

    @Test fun refusesWhatItCantUse() {
        assertFailsWith<SSHKeyError.NotOpenSSH> { OpenSSHKey.parse(res("rsa-pem")) }
        assertFailsWith<SSHKeyError.NotOpenSSH> { OpenSSHKey.parse("ssh-ed25519 AAAA") }
        assertFailsWith<SSHKeyError.NotOpenSSH> { OpenSSHKey.parse("-----BEGIN OPENSSH PRIVATE KEY-----\n!!!!\n-----END OPENSSH PRIVATE KEY-----") }
        assertFailsWith<SSHKeyError.NotOpenSSH> { OpenSSHKey.parse(res("ed25519").replace("-----END OPENSSH PRIVATE KEY-----", "")) }
        assertFailsWith<SSHKeyError.Encrypted> { OpenSSHKey.parse(res("ed25519-passphrase")) }
        val dss = assertFailsWith<SSHKeyError.Unsupported> { OpenSSHKey.parse(pem(build("ssh-dss", listOf(ByteArray(3))))) }
        assertEquals("ssh-dss", dss.type)
        assertTrue(dss.message.contains("ssh-dss"))
        assertFailsWith<SSHKeyError.Malformed> { OpenSSHKey.parse(pem(blob(res("ed25519")).copyOf(100))) }
    }

    /** The public key next to the private one, the check ints and the seed all have to agree. */
    @Test fun damagedKeys() {
        val good = blob(res("ed25519"))
        val r = Reader(good)
        r.bytes(15); r.data(); r.data(); r.data(); r.uint32()
        val outer = r.data()
        val section = r.data()
        val p = Reader(section)
        val check = p.uint32(); p.uint32()
        p.data()
        val pub = p.data()
        val secret = p.data()

        // check ints that differ
        assertFailsWith<SSHKeyError.Malformed> { OpenSSHKey.parse(pem(rebuild(outer, int(check) + int(check + 1) + string("ssh-ed25519") + string(pub) + string(secret) + string(ByteArray(0))))) }
        // another seed: the private key doesn't go with the public one
        val otherSeed = secret.copyOf().also { it[0] = (it[0] + 1).toByte() }
        assertFailsWith<SSHKeyError.Malformed> { OpenSSHKey.parse(pem(rebuild(outer, int(check) + int(check) + string("ssh-ed25519") + string(pub) + string(otherSeed) + string(ByteArray(0))))) }
        // the outer public key isn't this key's
        val otherOuter = outer.copyOf().also { it[it.size - 1] = (it[it.size - 1] + 1).toByte() }
        assertFailsWith<SSHKeyError.Malformed> { OpenSSHKey.parse(pem(rebuild(otherOuter, section))) }
        // as it was, it's fine
        assertEquals("ssh-ed25519", OpenSSHKey.parse(pem(rebuild(outer, section))).type)
    }

    @Test fun hostKeyLinesAndFingerprints() {
        for ((file, type) in types) {
            val line = res("$file.pub").trim()
            val k = assertNotNull(HostKey.parse(line), file)
            assertEquals(type, k.type)
            assertEquals(line.split(" ").take(2).joinToString(" "), k.line)
            assertEquals(res("$file.fp").trim(), k.fingerprint)
            assertEquals(res("$file.fp").trim(), HostKey.fingerprint(line))
        }
        val ed = res("ed25519.pub").trim().split(" ")
        assertNull(HostKey.parse(""))
        assertNull(HostKey.parse("ssh-ed25519"))
        assertNull(HostKey.parse("ssh-ed25519 not-base64!"))
        assertNull(HostKey.parse("ssh-rsa ${ed[1]}"), "a blob of another type than the line says")
        assertNull(HostKey.parse("ssh-ed25519 ${Base64.getEncoder().encodeToString(Base64.getDecoder().decode(ed[1]).copyOf(20))}"))
        assertEquals(HostKey.parse("${ed[0]} ${ed[1]}"), HostKey.parse("  ${ed[0]}  ${ed[1]} comment "))
        assertTrue(HostKey.parse(res("ed25519.pub")) != HostKey.parse(res("ecdsa256.pub")))
        assertEquals(listOf("rsa-sha2-512", "rsa-sha2-256", "ssh-rsa"), HostKey.algorithmsFor("ssh-rsa"))
    }

    @Test fun lineSplitter() {
        val s = LineSplitter()
        assertEquals(listOf(), s.feed("ab".toByteArray()))
        assertEquals(listOf("abc", ""), s.feed("c\n\n".toByteArray()))
        val e = "é".toByteArray()
        assertEquals(listOf(), s.feed(byteArrayOf(e[0])))
        assertEquals(listOf("é", "x"), s.feed(byteArrayOf(e[1]) + "\nx\nrest".toByteArray()))
        assertEquals(listOf("rest"), s.feed("\n".toByteArray()))
    }

    // building keys

    private fun blob(pemText: String): ByteArray =
        Base64.getDecoder().decode(pemText.lines().filter { it.isNotBlank() && !it.startsWith("-----") }.joinToString(""))

    private fun pem(blob: ByteArray): String =
        "-----BEGIN OPENSSH PRIVATE KEY-----\n" + Base64.getMimeEncoder(70, "\n".toByteArray()).encodeToString(blob) + "\n-----END OPENSSH PRIVATE KEY-----\n"

    private fun int(v: Long): ByteArray = byteArrayOf((v ushr 24).toByte(), (v ushr 16).toByte(), (v ushr 8).toByte(), v.toByte())
    private fun string(b: ByteArray): ByteArray = int(b.size.toLong()) + b
    private fun string(s: String): ByteArray = string(s.toByteArray())

    private fun rebuild(outer: ByteArray, section: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        out.write("openssh-key-v1".toByteArray() + 0)
        out.write(string("none")); out.write(string("none")); out.write(string(ByteArray(0)))
        out.write(int(1)); out.write(string(outer)); out.write(string(section))
        return out.toByteArray()
    }

    private fun build(type: String, fields: List<ByteArray>): ByteArray {
        val section = int(7) + int(7) + string(type) + fields.fold(ByteArray(0)) { a, f -> a + string(f) } + string(ByteArray(0))
        return rebuild(string(type), section)
    }

    private class Reader(private val d: ByteArray) {
        var i = 0
        fun bytes(n: Int) = d.copyOfRange(i, i + n).also { i += n }
        fun uint32(): Long = bytes(4).fold(0L) { a, b -> (a shl 8) or (b.toLong() and 0xff) }
        fun data() = bytes(uint32().toInt())
    }
}
