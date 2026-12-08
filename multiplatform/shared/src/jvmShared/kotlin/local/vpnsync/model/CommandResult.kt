package local.vpnsync.model

import local.vpnsync.tr

/** What an SSH command gives back. */
data class CommandResult(val code: Int, val stdout: ByteArray, val stderr: String) {
    val text: String get() = stdout.decodeToString()
    override fun equals(other: Any?): Boolean =
        other is CommandResult && code == other.code && stdout.contentEquals(other.stdout) && stderr == other.stderr
    override fun hashCode(): Int = 31 * (31 * code + stdout.contentHashCode()) + stderr.hashCode()
}

/** The ways an SSH command fails. */
sealed class SSHError(message: String) : Exception(message) {
    object HostKeyMismatch : SSHError(tr("The server's host key doesn't match the one VPN Sync trusts. Not connecting."))
    object BadPinnedKey : SSHError(tr("The trusted host key for this server is missing or damaged; export the servers from the Mac again."))
    object AuthFailed : SSHError(tr("The server didn't accept the key."))
    object Closed : SSHError(tr("The connection closed."))
    object Timeout : SSHError(tr("The server didn't answer in time."))
    /** A command that went on until now ended with this exit code and these error lines. */
    class Command(val code: Int, val err: String) : SSHError(
        err.split("\n").filter { it.isNotEmpty() }.takeLast(2).joinToString(" ").ifEmpty { tr("The server said no (exit %lld).", code) })
}

/** The command never reached the server (the connection was already gone), so it's safe to run again. */
class NotSent(val error: Throwable) : Exception(error.message, error)
