package local.vpnsync.probe

import java.math.BigInteger

// The two primitives the WireGuard handshake needs, written out from RFC 7748 and RFC 8439 so that one
// implementation runs everywhere: Android 8 (the app's minimum) lacks them in its JDK, and BouncyCastle, which
// sshj brings, is not on the compile classpath. They only ever see the probe peer's key and a handshake that is
// sent once, so they aren't written to run in constant time. Tests check them against the RFCs' vectors and,
// on the desktop, against the JDK's own.

/** X25519 (RFC 7748). */
object X25519 {
    private val p = BigInteger.ONE.shiftLeft(255) - BigInteger.valueOf(19)
    private val a24 = BigInteger.valueOf(121665)
    val basePoint = ByteArray(32).also { it[0] = 9 }

    private fun decodeLE(b: ByteArray): BigInteger = BigInteger(1, b.reversedArray())

    private fun encodeLE(n: BigInteger): ByteArray {
        val be = n.toByteArray()                        // big-endian, maybe with a leading 0
        val out = ByteArray(32)
        for (i in 0 until minOf(32, be.size)) out[i] = be[be.size - 1 - i]
        return out
    }

    /** The shared secret of scalar `k` and the public key (or base point) `u`; 32 bytes each. */
    fun scalarMult(k: ByteArray, u: ByteArray): ByteArray {
        require(k.size == 32 && u.size == 32) { "X25519 keys are 32 bytes" }
        val kc = k.copyOf()
        kc[0] = (kc[0].toInt() and 248).toByte()
        kc[31] = ((kc[31].toInt() and 127) or 64).toByte()
        val scalar = decodeLE(kc)
        val uc = u.copyOf()
        uc[31] = (uc[31].toInt() and 127).toByte()
        val x1 = decodeLE(uc).mod(p)
        var x2 = BigInteger.ONE; var z2 = BigInteger.ZERO
        var x3 = x1; var z3 = BigInteger.ONE
        var swap = false
        for (t in 254 downTo 0) {
            val bit = scalar.testBit(t)
            if (swap != bit) { val tx = x2; x2 = x3; x3 = tx; val tz = z2; z2 = z3; z3 = tz }
            swap = bit
            val a = (x2 + z2).mod(p); val aa = (a * a).mod(p)
            val b = (x2 - z2).mod(p); val bb = (b * b).mod(p)
            val e = (aa - bb).mod(p)
            val c = (x3 + z3).mod(p); val d = (x3 - z3).mod(p)
            val da = (d * a).mod(p); val cb = (c * b).mod(p)
            x3 = (da + cb).pow(2).mod(p)
            z3 = (x1 * (da - cb).pow(2)).mod(p)
            x2 = (aa * bb).mod(p)
            z2 = (e * (aa + a24 * e)).mod(p)
        }
        if (swap) { val tx = x2; x2 = x3; x3 = tx; val tz = z2; z2 = z3; z3 = tz }
        return encodeLE((x2 * z2.modPow(p - BigInteger.valueOf(2), p)).mod(p))
    }

    /** The public key of a private key. */
    fun publicKey(private: ByteArray): ByteArray = scalarMult(private, basePoint)

    /** The Diffie-Hellman result; null when it is all zeros (a public key of low order), as CryptoKit refuses it. */
    fun agree(private: ByteArray, public: ByteArray): ByteArray? =
        scalarMult(private, public).takeIf { r -> r.any { it.toInt() != 0 } }
}

/** ChaCha20-Poly1305 (RFC 8439). */
object ChaChaPoly {
    private fun rotl(x: Int, n: Int) = Integer.rotateLeft(x, n)

    private fun le32(b: ByteArray, o: Int) =
        (b[o].toInt() and 0xFF) or ((b[o + 1].toInt() and 0xFF) shl 8) or ((b[o + 2].toInt() and 0xFF) shl 16) or ((b[o + 3].toInt() and 0xFF) shl 24)

    private fun block(key: ByteArray, counter: Int, nonce: ByteArray): ByteArray {
        val s = IntArray(16)
        s[0] = 0x61707865; s[1] = 0x3320646e; s[2] = 0x79622d32; s[3] = 0x6b206574
        for (i in 0 until 8) s[4 + i] = le32(key, i * 4)
        s[12] = counter
        for (i in 0 until 3) s[13 + i] = le32(nonce, i * 4)
        val x = s.copyOf()
        fun qr(a: Int, b: Int, c: Int, d: Int) {
            x[a] += x[b]; x[d] = rotl(x[d] xor x[a], 16)
            x[c] += x[d]; x[b] = rotl(x[b] xor x[c], 12)
            x[a] += x[b]; x[d] = rotl(x[d] xor x[a], 8)
            x[c] += x[d]; x[b] = rotl(x[b] xor x[c], 7)
        }
        repeat(10) {
            qr(0, 4, 8, 12); qr(1, 5, 9, 13); qr(2, 6, 10, 14); qr(3, 7, 11, 15)
            qr(0, 5, 10, 15); qr(1, 6, 11, 12); qr(2, 7, 8, 13); qr(3, 4, 9, 14)
        }
        val out = ByteArray(64)
        for (i in 0 until 16) {
            val v = x[i] + s[i]
            for (j in 0 until 4) out[i * 4 + j] = (v ushr (8 * j)).toByte()
        }
        return out
    }

    private fun xor(key: ByteArray, nonce: ByteArray, data: ByteArray): ByteArray {
        val out = ByteArray(data.size)
        var counter = 1
        var i = 0
        while (i < data.size) {
            val ks = block(key, counter++, nonce)
            for (j in 0 until minOf(64, data.size - i)) out[i + j] = (data[i + j].toInt() xor ks[j].toInt()).toByte()
            i += 64
        }
        return out
    }

    private val poly1305P = BigInteger.ONE.shiftLeft(130) - BigInteger.valueOf(5)
    private val rMask = BigInteger("0ffffffc0ffffffc0ffffffc0fffffff", 16)

    private fun poly1305(key: ByteArray, msg: ByteArray): ByteArray {
        val r = BigInteger(1, key.copyOfRange(0, 16).reversedArray()).and(rMask)
        val s = BigInteger(1, key.copyOfRange(16, 32).reversedArray())
        var acc = BigInteger.ZERO
        var i = 0
        while (i < msg.size) {
            val n = minOf(16, msg.size - i)
            val chunk = msg.copyOfRange(i, i + n) + byteArrayOf(1)
            acc = ((acc + BigInteger(1, chunk.reversedArray())) * r).mod(poly1305P)
            i += 16
        }
        val tag = (acc + s).mod(BigInteger.ONE.shiftLeft(128)).toByteArray()      // big-endian
        val out = ByteArray(16)
        for (j in 0 until minOf(16, tag.size)) out[j] = tag[tag.size - 1 - j]
        return out
    }

    private fun pad16(n: Int) = ByteArray((16 - n % 16) % 16)
    private fun le64(v: Long) = ByteArray(8) { (v ushr (8 * it)).toByte() }

    /** The ciphertext followed by its 16-byte tag. `key` is 32 bytes, `nonce` 12. */
    fun seal(key: ByteArray, nonce: ByteArray, plain: ByteArray, ad: ByteArray): ByteArray {
        require(key.size == 32 && nonce.size == 12) { "ChaCha20-Poly1305 wants a 32-byte key and a 12-byte nonce" }
        val polyKey = block(key, 0, nonce).copyOf(32)
        val ct = xor(key, nonce, plain)
        val mac = ad + pad16(ad.size) + ct + pad16(ct.size) + le64(ad.size.toLong()) + le64(ct.size.toLong())
        return ct + poly1305(polyKey, mac)
    }
}
