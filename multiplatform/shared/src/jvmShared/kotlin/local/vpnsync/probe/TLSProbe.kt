package local.vpnsync.probe

import java.security.SecureRandom

/** A TLS ClientHello (VLESS + Reality looks like a TLS server). */
object TLSProbe {
    private fun u16(v: Int) = byteArrayOf((v shr 8 and 0xff).toByte(), (v and 0xff).toByte())
    private fun ext(type: Int, body: ByteArray) = u16(type) + u16(body.size) + body
    private fun random(n: Int) = ByteArray(n).also { SecureRandom().nextBytes(it) }

    /**
     * A TLS 1.3 ClientHello for `sni`; a server that answers with a handshake record is reachable.
     * (`random`, `sessionId` and `keyShare` are the hello's random parts; tests give them.)
     */
    fun clientHello(
        sni: String,
        random: ByteArray = random(32),
        sessionId: ByteArray = random(32),
        keyShare: ByteArray = X25519.publicKey(random(32)),
    ): ByteArray {
        val name = sni.toByteArray(Charsets.UTF_8)
        val sniExt = ext(0, u16(name.size + 3) + byteArrayOf(0) + u16(name.size) + name)
        val groups = ext(10, u16(2) + u16(0x001d))
        val sigs = ext(13, u16(8) + u16(0x0403) + u16(0x0804) + u16(0x0401) + u16(0x0807))
        val versions = ext(43, byteArrayOf(2) + u16(0x0304))
        val keyShareExt = ext(51, u16(36) + u16(0x001d) + u16(32) + keyShare)
        val alpn = ext(16, u16(9) + byteArrayOf(8) + "http/1.1".toByteArray())
        val exts = sniExt + groups + sigs + versions + keyShareExt + alpn
        var hello = u16(0x0303) + random
        hello += byteArrayOf(32) + sessionId                                              // session id
        hello += u16(6) + u16(0x1301) + u16(0x1302) + u16(0x1303) + byteArrayOf(1, 0)     // suites, no compression
        hello += u16(exts.size) + exts
        val hs = byteArrayOf(1) + byteArrayOf(0) + u16(hello.size) + hello
        return byteArrayOf(0x16, 0x03, 0x01) + u16(hs.size) + hs
    }
}
