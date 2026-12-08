package local.vpnsync.ssh

import java.net.ConnectException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertSame
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import local.vpnsync.model.NotSent
import local.vpnsync.model.SSHError

/** The dial race with fake connections: no network, virtual time. */
@OptIn(ExperimentalCoroutinesApi::class)
class DialerTest {
    private class Conn(val where: DialCandidate) {
        var closed = false
    }

    /** How each candidate behaves: after how long it logs in or fails, and whether it ignores being cancelled. */
    private class Plan(val after: Long, val error: Throwable? = null, val stubborn: Boolean = false)

    private class Fake(val scope: TestScope, val plans: Map<DialCandidate, Plan>) {
        val started = mutableListOf<Pair<DialCandidate, Long>>()
        val made = mutableListOf<Conn>()
        val cancelled = mutableListOf<DialCandidate>()

        suspend fun connect(c: DialCandidate): Conn {
            started += c to scope.currentTime
            val plan = plans.getValue(c)
            try {
                if (plan.stubborn) withContext(NonCancellable) { delay(plan.after) } else delay(plan.after)
            } catch (e: CancellationException) {
                cancelled += c
                throw e
            }
            plan.error?.let { throw it }
            return Conn(c).also { made += it }
        }

        fun close(c: Conn) { c.closed = true }
    }

    private val a22 = DialCandidate("a", 22)
    private val a8447 = DialCandidate("a", 8447)
    private val b22 = DialCandidate("b", 22)
    private val b8447 = DialCandidate("b", 8447)

    @Test fun portsAsTheIPhoneOrdersThem() {
        assertEquals(listOf(22), PortMemory.ports(22, null, null))
        assertEquals(listOf(22), PortMemory.ports(22, 22, 22))
        assertEquals(listOf(22), PortMemory.ports(22, 70000, null))
        assertEquals(listOf(22, 8447), PortMemory.ports(22, 8447, null))
        assertEquals(listOf(22, 8447), PortMemory.ports(22, 8447, 22))
        assertEquals(listOf(8447, 22), PortMemory.ports(22, 8447, 8447))

        assertEquals(Dialer.Ports(listOf(22, 8447), true), Dialer.ports(22, null, null))
        assertEquals(Dialer.Ports(listOf(8447), false), Dialer.ports(8447, null, null))
        assertEquals(Dialer.Ports(listOf(2222, 443), false), Dialer.ports(2222, 443, null))
        assertEquals(Dialer.Ports(listOf(443, 2222), false), Dialer.ports(2222, 443, 443))
        assertEquals(listOf(a22, a8447, b22, b8447), Dialer.candidates(listOf("a", "b"), listOf(22, 8447)))
    }

    @Test fun silence() {
        assertFalse(PortMemory.silence(SSHError.HostKeyMismatch))
        assertFalse(PortMemory.silence(SSHError.BadPinnedKey))
        assertFalse(PortMemory.silence(NotSent(SSHError.AuthFailed)))
        assertFalse(PortMemory.silence(CancellationException()))
        assertTrue(PortMemory.silence(SSHError.Timeout))
        assertTrue(PortMemory.silence(NotSent(SSHError.Closed)))
        assertTrue(PortMemory.silence(ConnectException("Connection refused")))
    }

    @Test fun startsEach2Point5SecondsApartAndTheFirstToLogInWins() = runTest {
        val f = Fake(this, mapOf(a22 to Plan(10_000), a8447 to Plan(1_000), b22 to Plan(100), b8447 to Plan(100)))
        val d = Dialer.race(listOf(a22, a8447, b22, b8447), connect = f::connect, close = f::close)
        assertEquals(a8447, DialCandidate(d.host, d.port))
        assertEquals(3_500, currentTime)
        assertEquals(listOf(a22 to 0L, a8447 to 2_500L), f.started)
        assertFalse(d.connection.closed)
        runCurrent()
        assertEquals(listOf(a22), f.cancelled)          // the slow one, cancelled; the later ones never started
        advanceUntilIdle()
        assertEquals(listOf(a22 to 0L, a8447 to 2_500L), f.started)
        assertEquals(1, f.made.size)
    }

    /** 1.8.0: it waited for the slowest port all the same. An attempt that doesn't stop when cancelled isn't waited for. */
    @Test fun doesntWaitForTheSlowest() = runTest {
        val f = Fake(this, mapOf(a22 to Plan(60_000, stubborn = true), a8447 to Plan(500)))
        val d = Dialer.race(listOf(a22, a8447), connect = f::connect, close = f::close)
        assertEquals(8447, d.port)
        assertEquals(3_000, currentTime)
        // 1.8.0: it could leave a second SSH session open. The stubborn one logs in later, and is closed.
        advanceUntilIdle()
        assertEquals(2, f.made.size)
        assertFalse(f.made.first { it.where == a8447 }.closed)
        assertTrue(f.made.first { it.where == a22 }.closed)
    }

    @Test fun aRefusedHostKeyAnswersAtOnce() = runTest {
        val f = Fake(this, mapOf(a22 to Plan(30_000), a8447 to Plan(100, SSHError.HostKeyMismatch)))
        assertSame(SSHError.HostKeyMismatch, assertFailsWith<SSHError> {
            Dialer.race(listOf(a22, a8447), connect = f::connect, close = f::close)
        })
        assertEquals(2_600, currentTime)
        runCurrent()
        assertEquals(listOf(a22), f.cancelled)
    }

    @Test fun aRefusedKeyAnswersAtOnce() = runTest {
        val f = Fake(this, mapOf(a22 to Plan(30_000), a8447 to Plan(100, SSHError.AuthFailed)))
        assertSame(SSHError.AuthFailed, assertFailsWith<SSHError> {
            Dialer.race(listOf(a22, a8447), connect = f::connect, close = f::close)
        })
    }

    /** When all fail: the first error that came (not a cancellation), once the last one has failed. */
    @Test fun errorsCombined() = runTest {
        val refused = ConnectException("Connection refused")
        val f = Fake(this, mapOf(a22 to Plan(12_000, SSHError.Timeout), a8447 to Plan(50, refused), b22 to Plan(12_000, SSHError.Closed)))
        val e = assertFailsWith<ConnectException> { Dialer.race(listOf(a22, a8447, b22), connect = f::connect, close = f::close) }
        assertEquals(refused.message, e.message)
        assertEquals(17_000, currentTime)       // b22 starts at 5 s and fails at 17 s
    }

    @Test fun nothingToTry() = runTest {
        assertSame(SSHError.Closed, assertFailsWith<SSHError> { Dialer.race<Conn>(emptyList(), connect = { error("no") }, close = {}) })
    }

    @Test fun oneCandidateIsTriedAlone() = runTest {
        val f = Fake(this, mapOf(a22 to Plan(20_000, SSHError.Timeout)))
        assertSame(SSHError.Timeout, assertFailsWith<SSHError> { Dialer.race(listOf(a22), connect = f::connect, close = f::close) })
        assertEquals(20_000, currentTime)
    }

    /** The dial given up on: every attempt is cancelled, and one that logs in anyway is closed. */
    @Test fun givenUp() = runTest {
        val f = Fake(this, mapOf(a22 to Plan(4_000, stubborn = true), a8447 to Plan(10_000)))
        val dial = async { Dialer.race(listOf(a22, a8447), connect = f::connect, close = f::close) }
        advanceTimeBy(3_000)
        runCurrent()
        dial.cancel()
        advanceUntilIdle()
        assertTrue(dial.isCancelled)
        assertEquals(listOf(a8447), f.cancelled)
        assertEquals(1, f.made.size)
        assertTrue(f.made[0].closed)
    }

    @Test fun directTellsTheStoreWhatToKeep() = runTest {
        // no second port on record: 8447 is tried after 22, and noted when it's the one that works
        var f = Fake(this, mapOf(a22 to Plan(30_000, SSHError.Timeout), a8447 to Plan(100)))
        var d = Dialer.direct(listOf("a"), 22, null, null, connect = f::connect, close = f::close)
        assertEquals(8447, d.dialed.port)
        assertEquals(8447, d.secondPort)
        assertEquals(8447, d.remember)
        // the normal port worked: nothing to keep
        f = Fake(this, mapOf(a22 to Plan(100), a8447 to Plan(100)))
        d = Dialer.direct(listOf("a"), 22, null, null, connect = f::connect, close = f::close)
        assertEquals(22, d.dialed.port)
        assertEquals(null, d.secondPort)
        assertEquals(null, d.remember)
        // a known second port: the remembered one goes first, and whichever works is remembered
        f = Fake(this, mapOf(a22 to Plan(100), a8447 to Plan(100), b22 to Plan(100), b8447 to Plan(100)))
        d = Dialer.direct(listOf("a", "b"), 22, 8447, 8447, connect = f::connect, close = f::close)
        assertEquals(a8447, f.started[0].first)
        assertEquals(8447, d.dialed.port)
        assertEquals(null, d.secondPort)
        assertEquals(8447, d.remember)
    }

    @Test fun staggerIsTheIPhones() {
        assertEquals(2.5.seconds, Dialer.stagger)
    }
}
