package local.vpnsync.tv

import java.security.MessageDigest
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import local.vpnsync.model.BackupSeal
import local.vpnsync.ssh.ExportedServer

/** What a sender hands to a TV. */
sealed interface TvHandOver

/** One device's profile on its way to a TV. */
@Serializable
data class TvProfile(val server: String, val device: String, val conf: String) : TvHandOver

/** Servers with their keys, for a TV that looks after them. (A TV with 1.20 says to these that they aren't a profile.) */
@Serializable
data class TvServerKeys(val servers: List<ExportedServer>) : TvHandOver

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

    fun seal(p: TvHandOver, code: String): ByteArray = BackupSeal.sealed(ASK, ROUNDS, when (p) {
        is TvProfile -> json.encodeToString(TvProfile.serializer(), p)
        is TvServerKeys -> json.encodeToString(TvServerKeys.serializer(), p)
    }.encodeToByteArray(), code)

    /** Throws [BackupSeal.Failure] when the code is another, and [IllegalArgumentException] when neither a profile nor servers are in it. */
    fun open(message: ByteArray, code: String): TvHandOver {
        val t = BackupSeal.opened(ASK, ROUNDS, message, code).decodeToString()
        return if ("servers" in json.parseToJsonElement(t).jsonObject) json.decodeFromString(TvServerKeys.serializer(), t)
        else json.decodeFromString(TvProfile.serializer(), t)
    }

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
