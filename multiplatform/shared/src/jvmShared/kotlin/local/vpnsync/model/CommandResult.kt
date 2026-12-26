package local.vpnsync.model

import local.vpnsync.tr

/** What an SSH command gives back. */
data class CommandResult(val code: Int, val stdout: ByteArray, val stderr: String) {
    val text: String get() = stdout.decodeToString()
    override fun equals(other: Any?): Boolean =
        other is CommandResult && code == other.code && stdout.contentEquals(other.stdout) && stderr == other.stderr
    override fun hashCode(): Int = 31 * (31 * code + stdout.contentHashCode()) + stderr.hashCode()
}

/** The ways an SSH command fails. (Each says its words when asked, not when it's made: the language may change.) */
sealed class SSHError : Exception() {
    object HostKeyMismatch : SSHError() {
        override val message: String get() = tr("The server's host key doesn't match the one VPN Sync trusts. Not connecting.")
    }
    object BadPinnedKey : SSHError() {
        override val message: String get() = tr("The trusted host key for this server is missing or damaged; export the servers from the Mac again.")
    }
    object AuthFailed : SSHError() {
        override val message: String get() = tr("The server didn't accept the key.")
    }
    object Closed : SSHError() {
        override val message: String get() = tr("The connection closed.")
    }
    object Timeout : SSHError() {
        override val message: String get() = tr("The server didn't answer in time.")
    }
    /** The name in the address isn't known to the internet (a typo, or no internet to ask). */
    object AddressNotFound : SSHError() {
        override val message: String get() = tr("The address wasn't found. Check it, and your internet.")
    }
    /** A command that went on until now ended with this exit code and these error lines. */
    class Command(val code: Int, val err: String) : SSHError() {
        override val message: String get() =
            err.split("\n").filter { it.isNotEmpty() }.takeLast(2).joinToString(" ").ifEmpty { tr("The server said no (exit %lld).", code) }
    }
}

/** The command never reached the server (no connection could be made, or it was already gone), so nothing was done and it's safe to run again. */
class NotSent(error: Throwable) : Exception(error.message, error) {
    /** Why not. (Coroutines may wrap an exception in a copy of itself, to add where it was waited for.) */
    val error: Throwable = (error as? NotSent)?.error ?: error
}

/**
 * The connection closed or went silent while a command ran: the server may have finished it, or be at it still. An error
 * the server or the login gave isn't that, nor one of a command that never went out ([NotSent]).
 */
fun answerLost(e: Throwable): Boolean = e is SSHError.Closed || e is SSHError.Timeout

/** What a change that failed says: also that nothing was done, when its command never went out. */
fun notDone(e: Throwable): String {
    val why = e.message?.takeIf { it.isNotEmpty() } ?: e.javaClass.simpleName
    return if (e is NotSent) sentences(why, tr("Nothing was changed.")) else why
}
