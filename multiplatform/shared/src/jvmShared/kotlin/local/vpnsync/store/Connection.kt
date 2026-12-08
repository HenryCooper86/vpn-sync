package local.vpnsync.store

// What the store needs of an SSH connection, so the tests can stand in for the server: the real one is SSHConnection
// (local.vpnsync.ssh), and SSHConnector makes those. Nothing here changes what goes over the wire.

import kotlin.time.Duration
import kotlinx.coroutines.flow.Flow
import local.vpnsync.model.CommandResult
import local.vpnsync.ssh.HostKey
import local.vpnsync.ssh.SSHConnection
import local.vpnsync.ssh.SSHEndpoint

/** One logged-in SSH connection to a server. */
interface ServerConnection {
    val isActive: Boolean
    /** The SSH port it's connected to. */
    val port: Int
    /** It went silent, or was cut off soon after it opened: what a network that blocks its port looks like. */
    val lookedBlocked: Boolean
    /** The jump server's connection it runs through; null for a direct one. */
    val jump: ServerConnection?
    /** Runs a command and returns everything it printed. Fails with NotSent when it never reached the server. */
    suspend fun run(command: String, stdin: ByteArray? = null, timeout: Duration): CommandResult
    /** A long command's output, line by line (vpn-status --watch). */
    fun lines(command: String, idle: Duration, ask: Duration? = null): Flow<String>
    fun close()
}

/** Makes connections: logs in with a pinned host key, directly or through a jump server's connection. */
interface Connector {
    suspend fun connect(endpoint: SSHEndpoint, through: ServerConnection?, timeout: Duration): ServerConnection
    /** The host key a server shows, before anything is pinned (a server added by hand). */
    suspend fun hostKey(host: String, port: Int): HostKey
}

/** The real thing: sshj. */
object SSHConnector : Connector {
    override suspend fun connect(endpoint: SSHEndpoint, through: ServerConnection?, timeout: Duration): ServerConnection {
        if (through == null) return SSHLink(SSHConnection.connect(endpoint, timeout), null)
        val via = (through as? SSHLink) ?: error("a jump through a connection that isn't SSH")
        return SSHLink(SSHConnection.connect(endpoint, via.ssh, timeout), via)
    }

    override suspend fun hostKey(host: String, port: Int): HostKey = HostKey.fetch(host, port)
}

/** An SSHConnection as the store uses it. */
class SSHLink(val ssh: SSHConnection, override val jump: SSHLink?) : ServerConnection {
    override val isActive: Boolean get() = ssh.isActive
    override val port: Int get() = ssh.port
    override val lookedBlocked: Boolean get() = ssh.lookedBlocked
    override suspend fun run(command: String, stdin: ByteArray?, timeout: Duration): CommandResult = ssh.run(command, stdin, timeout)
    override fun lines(command: String, idle: Duration, ask: Duration?): Flow<String> = ssh.lines(command, idle, ask)
    override fun close() = ssh.close()
}
