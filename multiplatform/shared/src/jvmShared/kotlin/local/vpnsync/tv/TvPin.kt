package local.vpnsync.tv

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.PBEKeySpec
import local.vpnsync.platform.Prefs
import local.vpnsync.platform.Secrets

/**
 * The PIN that changes to servers ask for on a TV (docs/tv-app.md). Wrong tries are counted before they're looked at and
 * kept, and the wait after too many is measured from this app's own start: neither ending the app nor setting the TV's clock
 * makes it shorter.
 */
class TvPin(private val prefs: Prefs, private val secrets: Secrets, private val nanos: () -> Long = System::nanoTime) {
    /** Whether there is one. One that can't be read counts as none, and then nothing can be changed. */
    var exists: Boolean by mutableStateOf(read() != null); private set
    private var wrong = prefs.int(WRONG) ?: 0
    private var began = nanos()

    /** Seconds until the next try is taken; 0: now. */
    val wait: Int get() {
        val ns = pause(wrong) * 1_000_000_000L - (nanos() - began)
        return if (ns <= 0) 0 else ((ns + 999_999_999) / 1_000_000_000).toInt()
    }

    /** Throws when the TV can't keep it. */
    fun set(pin: String) {
        require(isOne(pin))
        val salt = ByteArray(16).also { SecureRandom().nextBytes(it) }
        val b = Base64.getEncoder()
        secrets.set(ACCOUNT, b.encodeToString(salt) + ":" + b.encodeToString(hash(pin, salt)))
        count(0)
        exists = true
    }

    fun clear() {
        secrets.remove(ACCOUNT)
        count(0)
        exists = false
    }

    /** Whether it's the right one; always no while [wait] isn't over. Takes a moment: on a background thread. */
    @Synchronized fun check(pin: String): Boolean {
        if (wait > 0) return false
        val (salt, right) = read() ?: return false
        count(wrong + 1)
        if (!MessageDigest.isEqual(hash(pin, salt), right)) return false
        count(0)
        return true
    }

    private fun count(n: Int) { wrong = n; prefs.setInt(WRONG, n); began = nanos() }

    private fun read(): Pair<ByteArray, ByteArray>? = try {
        secrets.get(ACCOUNT)?.split(":")?.takeIf { it.size == 2 }?.let { Base64.getDecoder().decode(it[0]) to Base64.getDecoder().decode(it[1]) }
    } catch (_: Exception) { null }

    private fun hash(pin: String, salt: ByteArray): ByteArray =
        SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(PBEKeySpec(pin.toCharArray(), salt, ROUNDS, 256)).encoded

    companion object {
        const val LENGTH = 4
        const val TRIES = 5
        /** (a TV is slow, and more wouldn't help 4 digits: the Keystore's care and the wait do) */
        private const val ROUNDS = 20_000
        private const val ACCOUNT = "tv.pin"
        private const val WRONG = "tv.pin.wrong"

        fun isOne(pin: String): Boolean = pin.length == LENGTH && pin.all { it in '0'..'9' }

        /** Seconds to wait after [wrong] wrong tries in a row: none, then a minute, twice that each time, an hour at most. */
        fun pause(wrong: Int): Int = if (wrong < TRIES) 0 else minOf(3600, 60 shl minOf(wrong - TRIES, 6))
    }
}
