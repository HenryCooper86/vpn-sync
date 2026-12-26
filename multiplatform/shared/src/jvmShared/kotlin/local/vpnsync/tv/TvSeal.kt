package local.vpnsync.tv

import java.security.MessageDigest
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import local.vpnsync.model.BackupSeal

/** One device's profile on its way to a TV. */
@Serializable
data class TvProfile(val server: String, val device: String, val conf: String)

/**
 * What goes to a TV and back, sealed with the code on its screen: the backups' format (model/BackupSeal.kt) under first
 * lines of its own, so none is ever taken for another. `vpn-sync to-tv` makes the same.
 */
object TvSeal {
    internal val ASK = "VPNSYNC-TV 1\n".encodeToByteArray()
    internal val REPLY = "VPNSYNC-TV-REPLY 1\n".encodeToByteArray()
    /** (the code is 60 random bits, not a person's passphrase; and a TV's processor is slow) */
    const val ROUNDS = 200_000
    private val json = Json { ignoreUnknownKeys = true }

    fun seal(p: TvProfile, code: String): ByteArray =
        BackupSeal.sealed(ASK, ROUNDS, json.encodeToString(TvProfile.serializer(), p).encodeToByteArray(), code)

    /** Throws [BackupSeal.Failure] when the code is another, and [IllegalArgumentException] when a profile isn't in it. */
    fun open(message: ByteArray, code: String): TvProfile =
        json.decodeFromString(TvProfile.serializer(), BackupSeal.opened(ASK, ROUNDS, message, code).decodeToString())

    /** The TV's answer to [message]: "ok", or why it wasn't taken. It names the message, so an older answer isn't one to this. */
    fun reply(message: ByteArray, answer: String, code: String): ByteArray =
        BackupSeal.sealed(REPLY, ROUNDS, "${name(message)} $answer".encodeToByteArray(), code)

    /** The answer in [reply] to [message], or null when it isn't the TV's. */
    fun answer(reply: ByteArray, message: ByteArray, code: String): String? {
        val t = try { BackupSeal.opened(REPLY, ROUNDS, reply, code).decodeToString() } catch (_: BackupSeal.Failure) { return null }
        return t.takeIf { it.startsWith(name(message) + " ") }?.substringAfter(' ')
    }

    private fun name(m: ByteArray) = MessageDigest.getInstance("SHA-256").digest(m).joinToString("") { "%02x".format(it) }
}
