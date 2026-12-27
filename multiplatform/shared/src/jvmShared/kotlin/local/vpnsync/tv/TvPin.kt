package local.vpnsync.tv

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.PBEKeySpec
import local.vpnsync.platform.Secrets

/**
 * The PIN that changes to servers ask for on a TV (docs/tv-app.md). Wrong tries are counted before they're looked at and
 * kept beside it, and the wait after too many is measured from this app's own start: neither ending the app nor setting the
 * TV's clock makes it shorter. A try that can't be counted (a full disk) isn't looked at.
 */
class TvPin(private val secrets: Secrets, private val nanos: () -> Long = System::nanoTime) {
    private class Kept(val salt: ByteArray, val hash: ByteArray, val wrong: Int)

    /** Whether there is one. One that can't be read counts as none, and then nothing can be changed. */
    var exists: Boolean by mutableStateOf(false); private set
    @Volatile private var wrong = 0
    @Volatile private var began = nanos()

    init { look() }

    /** Looks again when none was there: right after the TV starts, its Keystore may not answer yet. */
    fun look() { if (!exists) read()?.let { wrong = it.wrong; began = nanos(); exists = true } }

    /** Seconds until the next try is taken; 0: now. */
    val wait: Int get() {
        val ns = pause(wrong) * 1_000_000_000L - (nanos() - began)
        return if (ns <= 0) 0 else ((ns + 999_999_999) / 1_000_000_000).toInt()
    }

    /** How many more may be wrong before there's a wait. */
    val triesLeft: Int get() = (TRIES - wrong).coerceAtLeast(0)

    /** Throws when the TV can't keep it. */
    fun set(pin: String) {
        require(isOne(pin))
        val salt = ByteArray(16).also { SecureRandom().nextBytes(it) }
        keep(Kept(salt, hash(pin, salt), 0))
        exists = true
    }

    /** None any more. (Where that can't be written down, the next thing that can takes it along.) */
    fun clear() {
        try { secrets.remove(ACCOUNT) } catch (_: Exception) {}
        wrong = 0
        exists = false
    }

    /** Whether it's the right one; always no while [wait] isn't over. Takes a moment: on a background thread. */
    @Synchronized fun check(pin: String): Boolean {
        val k = read() ?: return false
        if (k.wrong != wrong) { wrong = k.wrong; began = nanos() }
        if (wait > 0) return false
        try { keep(Kept(k.salt, k.hash, k.wrong + 1)) } catch (_: Exception) { return false }
        if (!MessageDigest.isEqual(hash(pin, k.salt), k.hash)) return false
        try { keep(Kept(k.salt, k.hash, 0)) } catch (_: Exception) {}
        return true
    }

    private fun keep(k: Kept) {
        val b = Base64.getEncoder()
        secrets.set(ACCOUNT, "$LENGTH:" + b.encodeToString(k.salt) + ":" + b.encodeToString(k.hash) + ":" + k.wrong)
        wrong = k.wrong; began = nanos()
    }

    private fun read(): Kept? = try {
        secrets.get(ACCOUNT)?.split(":")?.takeIf { it.size == 4 && it[0] == "$LENGTH" }?.let { Kept(Base64.getDecoder().decode(it[1]), Base64.getDecoder().decode(it[2]), it[3].toInt()) }
    } catch (_: Exception) { null }

    private fun hash(pin: String, salt: ByteArray): ByteArray =
        SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(PBEKeySpec(pin.toCharArray(), salt, ROUNDS, 256)).encoded

    companion object {
        const val LENGTH = 6
        const val TRIES = 5
        /** (a TV is slow, and more wouldn't help 6 digits: the Keystore's care and the wait do) */
        private const val ROUNDS = 20_000
        private const val ACCOUNT = "tv.pin"

        fun isOne(pin: String): Boolean = pin.length == LENGTH && pin.all { it in '0'..'9' }

        /** Seconds to wait after [wrong] wrong tries in a row: none, then a minute, twice that each time, an hour at most. */
        fun pause(wrong: Int): Int = if (wrong < TRIES) 0 else minOf(3600, 60 shl minOf(wrong - TRIES, 6))
    }
}
