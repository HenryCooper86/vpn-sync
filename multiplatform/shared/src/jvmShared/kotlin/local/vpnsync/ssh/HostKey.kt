package local.vpnsync.ssh

import java.security.MessageDigest
import java.security.PublicKey
import java.util.Base64
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import local.vpnsync.model.SSHError
import net.schmizz.sshj.SSHClient
import net.schmizz.sshj.common.Buffer
import net.schmizz.sshj.transport.verification.HostKeyVerifier

/**
 * A server's SSH host key: its type ("ssh-ed25519", "ecdsa-sha2-nistp256", "ssh-rsa"…) and its key blob, as a
 * known_hosts line has them. Pinned keys are compared blob for blob.
 */
class HostKey private constructor(val type: String, private val blob: ByteArray) {
    /** "ssh-ed25519 AAAA…", what's pinned. */
    val line: String get() = "$type ${Base64.getEncoder().encodeToString(blob)}"

    /** "SHA256:…", as `ssh-keygen -l` and `ssh` print it. */
    val fingerprint: String get() = fingerprint(blob)

    fun blob(): ByteArray = blob.copyOf()

    override fun equals(other: Any?): Boolean = other is HostKey && type == other.type && blob.contentEquals(other.blob)
    override fun hashCode(): Int = blob.contentHashCode()
    override fun toString(): String = "$type $fingerprint"

    /** The algorithms that sign with this key, for sshj to ask the server for, so the server shows this key. */
    internal val algorithms: List<String> get() = algorithmsFor(type)

    companion object {
        /** "type base64 [comment]"; null when it isn't a key sshj can read or its blob is of another type. */
        fun parse(line: String): HostKey? {
            SSHSetup.ensure()
            val parts = line.trim().split(Regex("\\s+"))
            if (parts.size < 2) return null
            val blob = try { Base64.getDecoder().decode(parts[1]) } catch (_: IllegalArgumentException) { return null }
            return try {
                val b = Buffer.PlainBuffer(blob)
                if (b.readString() != parts[0]) return null
                Buffer.PlainBuffer(blob).readPublicKey()
                HostKey(parts[0], blob)
            } catch (_: Exception) { null }
        }

        /** The key as sshj gives it in a host key check. */
        internal fun of(key: PublicKey): HostKey {
            val blob = Buffer.PlainBuffer().putPublicKey(key).compactData
            return HostKey(Buffer.PlainBuffer(blob).readString(), blob)
        }

        /** "SHA256:…" of a key line ("ssh-ed25519 AAAA…"); null when it isn't one. */
        fun fingerprint(line: String): String? = parse(line)?.fingerprint

        internal fun fingerprint(blob: ByteArray): String =
            "SHA256:" + Base64.getEncoder().withoutPadding().encodeToString(MessageDigest.getInstance("SHA-256").digest(blob))

        internal fun algorithmsFor(type: String): List<String> =
            if (type == "ssh-rsa") listOf("rsa-sha2-512", "rsa-sha2-256", "ssh-rsa") else listOf(type)

        /** Asked for when there's no pin yet: Ed25519 first, as `ssh` does. */
        private val preferred = listOf("ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521",
            "rsa-sha2-512", "rsa-sha2-256")

        /**
         * The host key a server shows, for a server added by hand: shown to the user, and pinned once they accept it.
         * The connection stops in the key exchange, the moment the key is known: nothing is logged in to, nothing
         * is sent to the server but the exchange itself, and nothing else can use it.
         */
        suspend fun fetch(host: String, port: Int = 22, timeout: Duration = 12.seconds): HostKey {
            SSHSetup.ensure()
            var seen: HostKey? = null
            val checks = SSHConnection.Checks()
            val factory = EarSocketFactory(Ear())
            val client = SSHClient(SSHSetup.config).apply {
                socketFactory = factory
                connectTimeout = timeout.inWholeMilliseconds.toInt()
                transport.timeoutMs = timeout.inWholeMilliseconds.toInt()
                addHostKeyVerifier(object : HostKeyVerifier {
                    override fun verify(hostname: String?, port: Int, key: PublicKey): Boolean {
                        seen = of(key)
                        return false
                    }
                    override fun findExistingAlgorithms(hostname: String?, port: Int): List<String> = preferred
                })
            }
            try {
                blockingIO(onCancel = { factory.cancel(); closeLater(client) }, onLate = { closeLater(client) }) {
                    client.connect(host, port)
                }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                seen?.let { return it }
                currentCoroutineContext().ensureActive()
                throw checks.explain(e)
            } finally {
                closeLater(client)
            }
            return seen ?: throw SSHError.Closed
        }
    }
}
