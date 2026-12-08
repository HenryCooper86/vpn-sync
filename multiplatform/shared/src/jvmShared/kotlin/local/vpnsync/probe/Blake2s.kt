package local.vpnsync.probe

/** BLAKE2s (RFC 7693), for WireGuard. */
object BLAKE2s {
    private val iv = intArrayOf(0x6A09E667, 0xBB67AE85.toInt(), 0x3C6EF372, 0xA54FF53A.toInt(), 0x510E527F, 0x9B05688C.toInt(), 0x1F83D9AB, 0x5BE0CD19)
    private val sigma = arrayOf(
        intArrayOf(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15), intArrayOf(14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3),
        intArrayOf(11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4), intArrayOf(7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8),
        intArrayOf(9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13), intArrayOf(2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9),
        intArrayOf(12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11), intArrayOf(13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10),
        intArrayOf(6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5), intArrayOf(10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0))

    fun hash(data: ByteArray, key: ByteArray = ByteArray(0), outLen: Int = 32): ByteArray {
        val h = iv.copyOf()
        h[0] = h[0] xor 0x01010000 xor (key.size shl 8) xor outLen
        var buf = if (key.isNotEmpty()) key + ByteArray(64 - key.size) else ByteArray(0)
        buf += data
        var t = 0L
        if (buf.isEmpty()) buf = ByteArray(64)
        val blocks = (buf.size + 63) / 64
        val totalLen = buf.size.toLong()
        buf += ByteArray(blocks * 64 - buf.size)
        for (b in 0 until blocks) {
            val last = b == blocks - 1
            t = if (last) totalLen else t + 64
            if (key.isEmpty() && data.isEmpty()) t = 0
            compress(h, buf.copyOfRange(b * 64, b * 64 + 64), t, last)
        }
        val out = ByteArray(32)
        for (i in 0 until 8) for (j in 0 until 4) out[i * 4 + j] = (h[i] ushr (8 * j)).toByte()
        return out.copyOf(outLen)
    }

    private fun compress(h: IntArray, block: ByteArray, t: Long, last: Boolean) {
        val m = IntArray(16) { i ->
            (block[i * 4].toInt() and 0xFF) or ((block[i * 4 + 1].toInt() and 0xFF) shl 8) or
                ((block[i * 4 + 2].toInt() and 0xFF) shl 16) or ((block[i * 4 + 3].toInt() and 0xFF) shl 24)
        }
        val v = h + iv
        v[12] = v[12] xor t.toInt(); v[13] = v[13] xor (t ushr 32).toInt()
        if (last) v[14] = v[14].inv()
        fun g(a: Int, b: Int, c: Int, d: Int, x: Int, y: Int) {
            v[a] = v[a] + v[b] + x; v[d] = Integer.rotateRight(v[d] xor v[a], 16)
            v[c] = v[c] + v[d]; v[b] = Integer.rotateRight(v[b] xor v[c], 12)
            v[a] = v[a] + v[b] + y; v[d] = Integer.rotateRight(v[d] xor v[a], 8)
            v[c] = v[c] + v[d]; v[b] = Integer.rotateRight(v[b] xor v[c], 7)
        }
        for (r in 0 until 10) {
            val s = sigma[r]
            g(0, 4, 8, 12, m[s[0]], m[s[1]]); g(1, 5, 9, 13, m[s[2]], m[s[3]])
            g(2, 6, 10, 14, m[s[4]], m[s[5]]); g(3, 7, 11, 15, m[s[6]], m[s[7]])
            g(0, 5, 10, 15, m[s[8]], m[s[9]]); g(1, 6, 11, 12, m[s[10]], m[s[11]])
            g(2, 7, 8, 13, m[s[12]], m[s[13]]); g(3, 4, 9, 14, m[s[14]], m[s[15]])
        }
        for (i in 0 until 8) h[i] = h[i] xor v[i] xor v[i + 8]
    }

    /** HMAC with BLAKE2s-256 (block 64 bytes), as WireGuard's KDF uses it. */
    fun hmac(key: ByteArray, msg: ByteArray): ByteArray {
        var k = if (key.size > 64) hash(key) else key
        k += ByteArray(64 - k.size)
        val ipad = ByteArray(64) { (k[it].toInt() xor 0x36).toByte() }
        val opad = ByteArray(64) { (k[it].toInt() xor 0x5c).toByte() }
        return hash(opad + hash(ipad + msg))
    }
}
