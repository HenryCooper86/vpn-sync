package local.vpnsync.ssh

// The file the Mac (and this app) exports for another device ("VPN Sync servers.vpnsync"): each server's address,
// SSH login, pinned host key and private key, encrypted with a passphrase shown once. The Apple apps' format
// (shared/ServerBundle.swift), byte for byte where it matters:
//
//   { "format": "vpnsync-servers", "version": 1, "kdf": "pbkdf2-sha256", "rounds": 600000,
//     "salt": base64(16 random bytes), "box": base64(AES-GCM sealed box, nonce+ciphertext+tag) }
//
// The sealed JSON is ServerBundle.Payload. The key is PBKDF2-SHA256(passphrase, salt, rounds).

import java.security.SecureRandom
import java.text.BreakIterator
import java.time.Instant
import java.time.OffsetDateTime
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.util.Base64
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import local.vpnsync.cloud.AWSKey
import local.vpnsync.tr

@Serializable
data class ExportedServer(
    val name: String,
    val host: String,
    val user: String,
    val port: Int,
    /** Another exported server's name. */
    val jump: String? = null,
    /** This server's address as seen from the jump server. */
    val privateIP: String? = null,
    val lastIP: String? = null,
    /** "ssh-ed25519 AAAA…" */
    val hostKey: String,
    /** OpenSSH private key (PEM text). */
    val key: String,
    /** SSH's second port (vpn-ssh-port). */
    val altPort: Int? = null,
    /** Lightsail region and instance name, for Start/Stop Server. */
    val region: String? = null,
    val instance: String? = null,
    /** hetzner, digitalocean, vultr, tencent, alibaba or huawei, and the provider's id for it (REGION:ID for the last three). */
    val provider: String? = null,
    val providerID: String? = null,
) {
    /** Never the key. */
    override fun toString(): String = "ExportedServer($name, $user@$host:$port)"
}

sealed class ServerBundleError : Exception() {
    object NotABundle : ServerBundleError() {
        override val message: String get() = tr("This isn't a VPN Sync servers file.")
    }
    object WrongPassphrase : ServerBundleError() {
        override val message: String get() = tr("That passphrase doesn't open this file.")
    }
    object NewerVersion : ServerBundleError() {
        override val message: String get() = tr("This file is from a newer VPN Sync; update the app.")
    }
}

/** Dates as Swift's `.iso8601` writes them: "2026-12-07T10:25:25Z" (whole seconds, UTC). */
object ISO8601Seconds : KSerializer<Instant> {
    override val descriptor: SerialDescriptor = PrimitiveSerialDescriptor("ISO8601Seconds", PrimitiveKind.STRING)
    override fun serialize(encoder: Encoder, value: Instant) =
        encoder.encodeString(DateTimeFormatter.ISO_INSTANT.format(value.truncatedTo(ChronoUnit.SECONDS)))
    override fun deserialize(decoder: Decoder): Instant =
        OffsetDateTime.parse(decoder.decodeString(), DateTimeFormatter.ISO_OFFSET_DATE_TIME).toInstant()
}

object ServerBundle {
    @Serializable
    data class Payload(
        @Serializable(with = ISO8601Seconds::class) val exported: Instant,
        val servers: List<ExportedServer>,
        /** The Lightsail key, only when the export included it (Start/Stop Server on the phone). */
        val aws: AWSKey? = null,
        /** The API tokens of Hetzner, DigitalOcean and Vultr, and the key pairs ("KEYID:SECRET") of Tencent, Alibaba and Huawei, by the provider's raw value, only those the export was asked to include (1.7.0). */
        val tokens: Map<String, String>? = null,
    ) {
        override fun toString(): String = "Payload($exported, ${servers.size} servers)"
    }

    @Serializable
    private data class Envelope(val format: String, val version: Int, val kdf: String, val rounds: Int, val salt: String, val box: String)

    const val ROUNDS = 600_000
    /** What a file may ask for: fewer would be weak, and a made-up huge number would never finish. */
    private val roundsAllowed = 100_000..5_000_000

    private val json = Json { ignoreUnknownKeys = true; explicitNulls = false }
    private val random = SecureRandom()

    fun seal(servers: List<ExportedServer>, aws: AWSKey? = null, tokens: Map<String, String>? = null, passphrase: CharArray,
             exported: Instant = Instant.now()): ByteArray {
        val salt = ByteArray(16).also { random.nextBytes(it) }
        val plain = json.encodeToString(Payload.serializer(),
            Payload(exported, servers, aws, tokens?.takeIf { it.isNotEmpty() })).encodeToByteArray()
        val nonce = ByteArray(12).also { random.nextBytes(it) }
        val key = key(passphrase, salt, ROUNDS)
        val sealed = try {
            Cipher.getInstance("AES/GCM/NoPadding").run {
                init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
                doFinal(plain)                                     // ciphertext + tag
            }
        } finally {
            key.fill(0)
            plain.fill(0)
        }
        val b64 = Base64.getEncoder()
        // as Swift's JSONEncoder writes it with .prettyPrinted and .sortedKeys
        val env = Envelope("vpnsync-servers", 1, "pbkdf2-sha256", ROUNDS, b64.encodeToString(salt), b64.encodeToString(nonce + sealed))
        return ("{\n" +
            "  \"box\" : \"${env.box}\",\n" +
            "  \"format\" : \"${env.format}\",\n" +
            "  \"kdf\" : \"${env.kdf}\",\n" +
            "  \"rounds\" : ${env.rounds},\n" +
            "  \"salt\" : \"${env.salt}\",\n" +
            "  \"version\" : ${env.version}\n" +
            "}").encodeToByteArray()
    }

    fun seal(servers: List<ExportedServer>, aws: AWSKey? = null, tokens: Map<String, String>? = null, passphrase: String): ByteArray {
        val chars = passphrase.toCharArray()
        try { return seal(servers, aws, tokens, chars) } finally { chars.fill('\u0000') }
    }

    fun open(data: ByteArray, passphrase: CharArray): Payload {
        // the version first: a newer file may not have the rest
        val obj = try { json.parseToJsonElement(data.decodeToString()).jsonObject } catch (_: Exception) { throw ServerBundleError.NotABundle }
        val format = (obj["format"] as? JsonPrimitive)?.takeIf { it.isString }?.content
        val version = (obj["version"] as? JsonPrimitive)?.takeIf { !it.isString }?.intOrNull
        if (format != "vpnsync-servers" || version == null) throw ServerBundleError.NotABundle
        if (version < 1) throw ServerBundleError.NotABundle
        if (version > 1) throw ServerBundleError.NewerVersion
        val env = try { json.decodeFromJsonElement(Envelope.serializer(), obj) } catch (_: Exception) { throw ServerBundleError.NotABundle }
        if (env.kdf != "pbkdf2-sha256" || env.rounds !in roundsAllowed) throw ServerBundleError.NotABundle
        val salt = base64(env.salt) ?: throw ServerBundleError.NotABundle
        val box = base64(env.box) ?: throw ServerBundleError.NotABundle
        if (box.size < 12 + 16) throw ServerBundleError.NotABundle
        val key = key(passphrase, salt, env.rounds)
        val plain = try {
            Cipher.getInstance("AES/GCM/NoPadding").run {
                init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, box, 0, 12))
                doFinal(box, 12, box.size - 12)
            }
        } catch (_: AEADBadTagException) {
            throw ServerBundleError.WrongPassphrase
        } catch (_: java.security.GeneralSecurityException) {
            throw ServerBundleError.WrongPassphrase
        } finally {
            key.fill(0)
        }
        try {
            return json.decodeFromString(Payload.serializer(), plain.decodeToString())
        } catch (_: Exception) {
            // (Swift throws its decoding error, "The data couldn't be read because it is missing.")
            throw ServerBundleError.NotABundle
        } finally {
            plain.fill(0)
        }
    }

    fun open(data: ByteArray, passphrase: String): Payload {
        val chars = passphrase.toCharArray()
        try { return open(data, chars) } finally { chars.fill('\u0000') }
    }

    /** A passphrase people can type: 4 groups of 4 letters/digits without look-alikes (~80 bits). */
    fun makePassphrase(): String {
        val chars = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
        return (0 until 4).joinToString("-") { (0 until 4).map { chars[random.nextInt(chars.length)] }.joinToString("") }
    }

    /** Passphrases are compared without case, spaces or dashes, so typing on a phone is forgiving. */
    fun normalized(p: String): String {
        // Swift: p.uppercased().filter { $0.isLetter || $0.isNumber }, a character (grapheme) at a time, by its first scalar
        val up = p.uppercase()
        val out = StringBuilder()
        val it = BreakIterator.getCharacterInstance().apply { setText(up) }
        var start = it.first()
        var end = it.next()
        while (end != BreakIterator.DONE) {
            val cp = up.codePointAt(start)
            if (Character.isAlphabetic(cp) || Character.getNumericValue(cp) != -1 || Character.isDigit(cp)) out.append(up, start, end)
            start = end
            end = it.next()
        }
        return out.toString()
    }

    private fun key(passphrase: CharArray, salt: ByteArray, rounds: Int): ByteArray {
        val pw = normalized(String(passphrase)).toCharArray()
        val spec = PBEKeySpec(pw, salt, rounds, 256)
        try {
            // (both Java's and BouncyCastle's PBKDF2 take the characters as UTF-8, as the Swift does)
            return SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
        } finally {
            spec.clearPassword()
            pw.fill('\u0000')
        }
    }

    private fun base64(s: String): ByteArray? = try { Base64.getDecoder().decode(s) } catch (_: IllegalArgumentException) { null }
}
