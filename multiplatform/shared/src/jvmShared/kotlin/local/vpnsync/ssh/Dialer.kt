package local.vpnsync.ssh

// The iPhone's dial (ios/VPNSyncPhone/Model/Store.swift: dial, dialOne, DialRace) and PortMemory
// (ios/VPNSyncPhone/SSH/PortMemory.swift) without the storage: the store keeps the remembered port and is told which
// one won.

import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import local.vpnsync.model.NotSent
import local.vpnsync.model.SSHError

/**
 * Which of a server's SSH ports to try first (vpn-ssh-port gives it a second one). Some networks block the normal
 * port; the one that worked last on a network goes first there, the other one after it.
 */
object PortMemory {
    fun ports(normal: Int, alt: Int?, first: Int?): List<Int> {
        if (alt == null || alt == normal || alt !in 1..65535) return listOf(normal)
        return if (first == alt) listOf(alt, normal) else listOf(normal, alt)
    }

    /** Whether another port is worth trying: nothing answered, as opposed to a server that said no. */
    fun silence(e: Throwable): Boolean = when ((e as? NotSent)?.error ?: e) {
        SSHError.HostKeyMismatch, SSHError.BadPinnedKey, SSHError.AuthFailed -> false
        is CancellationException -> false
        else -> true
    }
}

/** One address and port to try. */
data class DialCandidate(val host: String, val port: Int)

/** The connection that logged in first, and where. */
data class Dialed<C>(val connection: C, val host: String, val port: Int)

/**
 * A direct dial's answer. [secondPort]: VPN Sync's usual second SSH port (8447) worked on a server that had none on
 * record, so the store notes it as the server's second port. [remember]: the port to remember for this network
 * (null: nothing to remember, the server has one port).
 */
data class DirectDial<C>(val dialed: Dialed<C>, val secondPort: Int?, val remember: Int?)

object Dialer {
    /** Each address and port starts this long after the one before it. */
    val stagger: Duration = 2.5.seconds

    /** VPN Sync's second SSH port when the server doesn't say. */
    const val DEFAULT_SECOND_PORT = 8447

    /** The ports a direct dial tries, and whether 8447 is among them only because no second port is known. */
    data class Ports(val ports: List<Int>, val probesDefaultSecond: Boolean)

    fun ports(normal: Int, alt: Int?, remembered: Int?): Ports {
        val ports = PortMemory.ports(normal, alt, remembered).toMutableList()
        // no second port on record: VPN Sync's usual one is tried too, after the others, in case this network
        // swallows the normal port (the pinned host key is checked all the same)
        val probe = alt == null && DEFAULT_SECOND_PORT !in ports
        if (probe) ports += DEFAULT_SECOND_PORT
        return Ports(ports, probe)
    }

    /** The preferred address's ports first, then the next address's. */
    fun candidates(hosts: List<String>, ports: List<Int>): List<DialCandidate> =
        hosts.flatMap { h -> ports.map { DialCandidate(h, it) } }

    /**
     * Tries the candidates side by side, each [stagger] after the one before (Happy Eyeballs style): the first to log in
     * wins. It answers as soon as one has logged in: the others are cancelled (which closes what they opened at once)
     * and not waited for, and one that still logs in after that is closed with [close]. A host key or key that's
     * refused answers at once; otherwise the first error that isn't a cancellation, once every one has failed.
     */
    @OptIn(ExperimentalCoroutinesApi::class)
    suspend fun <C> race(
        candidates: List<DialCandidate>,
        stagger: Duration = this.stagger,
        connect: suspend (DialCandidate) -> C,
        close: (C) -> Unit,
    ): Dialed<C> {
        if (candidates.isEmpty()) throw SSHError.Closed
        if (candidates.size == 1) {
            val c = candidates[0]
            return Dialed(connect(c), c.host, c.port)
        }
        val race = Race<C>(candidates.size, close)
        // the attempts aren't children of the caller: answering doesn't wait for them to end
        val scope = CoroutineScope(currentCoroutineContext().minusKey(Job) + SupervisorJob())
        for ((i, cand) in candidates.withIndex()) {
            scope.launch {
                val c = try {
                    if (i > 0) delay(stagger * i)
                    connect(cand)
                } catch (e: Throwable) {
                    race.failed(e)
                    return@launch
                }
                race.won(Dialed(c, cand.host, cand.port))
            }
        }
        var answered = false
        try {
            return race.answer.await().also { answered = true }
        } finally {
            race.cancel()
            scope.cancel()
            // the caller was cancelled just as one won: nobody takes it, so it's closed
            if (!answered && race.answer.isCompleted && race.answer.getCompletionExceptionOrNull() == null) {
                close(race.answer.getCompleted().connection)
            }
        }
    }

    /** [race] with SSH connections, directly or through [through] (a jump server's connection). */
    suspend fun dial(hosts: List<String>, ports: List<Int>, user: String, key: OpenSSHKey, hostKey: String,
                     through: SSHConnection? = null, timeout: Duration = 12.seconds): Dialed<SSHConnection> =
        race(candidates(hosts, ports), connect = { c ->
            val e = SSHEndpoint(c.host, c.port, user, key, hostKey)
            if (through != null) SSHConnection.connect(e, through, timeout) else SSHConnection.connect(e, timeout)
        }, close = { it.close() })

    /**
     * A direct dial, as the iPhone makes it once a jump server isn't used: [hosts] (the last known IP, then the configured
     * host) × the ports ([remembered] is the one that worked last on this network). What the store should keep comes back.
     */
    suspend fun <C> direct(
        hosts: List<String>, normal: Int, alt: Int?, remembered: Int?,
        stagger: Duration = this.stagger,
        connect: suspend (DialCandidate) -> C, close: (C) -> Unit,
    ): DirectDial<C> {
        val plan = ports(normal, alt, remembered)
        val d = race(candidates(hosts, plan.ports), stagger, connect, close)
        val second = if (plan.probesDefaultSecond && d.port == DEFAULT_SECOND_PORT) DEFAULT_SECOND_PORT else null
        val remember = if (alt != null || d.port == DEFAULT_SECOND_PORT) d.port else null
        return DirectDial(d, second, remember)
    }

    /** [direct] with SSH connections. */
    suspend fun direct(hosts: List<String>, normal: Int, alt: Int?, remembered: Int?, user: String, key: OpenSSHKey,
                       hostKey: String, timeout: Duration = 12.seconds): DirectDial<SSHConnection> =
        direct(hosts, normal, alt, remembered, connect = { c ->
            SSHConnection.connect(SSHEndpoint(c.host, c.port, user, key, hostKey), timeout)
        }, close = { it.close() })
}

/**
 * The attempts of one staggered dial. The first to log in answers; one that still logs in after the answer (or after
 * the dial was given up on) is closed, so no session is left open. A host key or key that's refused answers at once too.
 */
private class Race<C>(attempts: Int, private val close: (C) -> Unit) {
    val answer = CompletableDeferred<Dialed<C>>()
    private val lock = Any()
    private var over = false
    private var left = attempts
    private var error: Throwable? = null

    fun won(d: Dialed<C>) {
        val late = synchronized(lock) {
            left -= 1
            if (over) true else { over = true; false }
        }
        if (late) close(d.connection)      // too late: another one answered, or the dial was given up on
        else answer.complete(d)
    }

    fun failed(e: Throwable) {
        val refused = when ((e as? NotSent)?.error ?: e) {
            SSHError.HostKeyMismatch, SSHError.AuthFailed, SSHError.BadPinnedKey -> true
            else -> false
        }
        val end = synchronized(lock) {
            left -= 1
            if (over) return
            if (!refused && e !is CancellationException && error == null) error = e
            if (!refused && left > 0) return
            over = true
            if (refused) e else error ?: SSHError.Closed
        }
        answer.completeExceptionally(end)
    }

    /** The dial itself is over (answered, or given up on). */
    fun cancel() {
        synchronized(lock) { over = true }
    }
}
