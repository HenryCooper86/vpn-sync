package local.vpnsync.probe

import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/** OpenVPN tls-crypt hard reset. */
object OpenVPNProbe {
    /**
     * P_CONTROL_HARD_RESET_CLIENT_V2 wrapped with the client's half of the tls-crypt key.
     * (`sessionId` and `time`, in epoch seconds, are for tests.)
     */
    fun hardReset(
        key: ByteArray,
        sessionId: ByteArray = ByteArray(8).also { SecureRandom().nextBytes(it) },
        time: Long = System.currentTimeMillis() / 1000,
    ): ByteArray {
        // the static key is two halves of (cipher 64, hmac 64); the client sends with the second
        val base = 128
        val ke = key.copyOfRange(base, base + 32)
        val ka = key.copyOfRange(base + 64, base + 96)
        var header = byteArrayOf((7 shl 3).toByte())                    // opcode 7, key id 0
        header += sessionId                                             // session id
        header += be32(1) + be32(time)
        val plain = byteArrayOf(0, 0, 0, 0, 0)                          // no acks, message packet id 0
        val tag = Mac.getInstance("HmacSHA256").run {
            init(SecretKeySpec(ka, "HmacSHA256"))
            doFinal(header + plain)
        }
        return header + tag + aesCTR(ke, tag.copyOf(16), plain)
    }

    private fun be32(v: Long) = ByteArray(4) { (v ushr (8 * (3 - it))).toByte() }

    private fun aesCTR(key: ByteArray, iv: ByteArray, data: ByteArray): ByteArray =
        Cipher.getInstance("AES/CTR/NoPadding").run {
            init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(iv))
            doFinal(data)
        }
}
