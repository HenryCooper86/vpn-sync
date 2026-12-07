package local.vpnsync.probe

import java.security.SecureRandom
import java.time.Instant

/** A WireGuard handshake initiation (Noise_IKpsk2). */
object WireGuardProbe {
    /**
     * The 148-byte initiation message from the probe peer to the server. A new ephemeral key, sender index and
     * timestamp each time (`ephemeralPrivate`, `sender` and `now` are for tests). Throws when a key isn't 32 bytes.
     */
    fun initiation(
        serverPublic: ByteArray,
        probePrivate: ByteArray,
        ephemeralPrivate: ByteArray = ByteArray(32).also { SecureRandom().nextBytes(it) },
        sender: Long = generateSequence { SecureRandom().nextInt().toLong() and 0xFFFFFFFFL }.first { it != 0L },
        now: Double = Instant.now().let { it.epochSecond + it.nano / 1e9 },
    ): ByteArray {
        require(serverPublic.size == 32 && probePrivate.size == 32 && ephemeralPrivate.size == 32) { "WireGuard keys are 32 bytes" }
        val construction = "Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s".toByteArray()
        val identifier = "WireGuard v1 zx2c4 Jason@zx2c4.com".toByteArray()
        val sPub = X25519.publicKey(probePrivate)
        val ePub = X25519.publicKey(ephemeralPrivate)

        var ck = BLAKE2s.hash(construction)
        var h = BLAKE2s.hash(ck + identifier)
        h = BLAKE2s.hash(h + serverPublic)
        // ephemeral
        ck = kdf(ck, ePub, 1)[0]
        h = BLAKE2s.hash(h + ePub)
        // static
        var k = kdf(ck, dh(ephemeralPrivate, serverPublic), 2); ck = k[0]
        val encStatic = aead(k[1], sPub, h)
        h = BLAKE2s.hash(h + encStatic)
        // timestamp
        k = kdf(ck, dh(probePrivate, serverPublic), 2); ck = k[0]
        val encTime = aead(k[1], tai64n(now), h)

        var msg = byteArrayOf(1, 0, 0, 0)
        msg += ByteArray(4) { (sender ushr (8 * it)).toByte() }
        msg += ePub + encStatic + encTime
        val mac1Key = BLAKE2s.hash("mac1----".toByteArray() + serverPublic)
        msg += BLAKE2s.hash(msg, key = mac1Key, outLen = 16)
        msg += ByteArray(16)                            // mac2: no cookie
        return msg
    }

    private fun dh(private: ByteArray, public: ByteArray): ByteArray = X25519.agree(private, public) ?: ByteArray(32)

    private fun kdf(key: ByteArray, input: ByteArray, n: Int): List<ByteArray> {
        val t0 = BLAKE2s.hmac(key, input)
        val t1 = BLAKE2s.hmac(t0, byteArrayOf(1))
        if (n == 1) return listOf(t1)
        return listOf(t1, BLAKE2s.hmac(t0, t1 + byteArrayOf(2)))
    }

    private fun aead(key: ByteArray, plain: ByteArray, ad: ByteArray): ByteArray = ChaChaPoly.seal(key, ByteArray(12), plain, ad)

    private fun tai64n(now: Double): ByteArray {
        val secs = 0x400000000000000aL + now.toLong()
        val nanos = ((now - Math.floor(now)) * 1e9).toLong().toInt()
        return ByteArray(8) { (secs ushr (8 * (7 - it))).toByte() } + ByteArray(4) { (nanos ushr (8 * (3 - it))).toByte() }
    }
}
