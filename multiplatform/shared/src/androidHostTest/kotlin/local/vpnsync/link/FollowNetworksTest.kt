package local.vpnsync.link

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest

/** When the library is told of another network. The networks are names, and each leads to the internet or doesn't. */
@OptIn(ExperimentalCoroutinesApi::class)
class FollowNetworksTest {
    private val wifi = mapOf("wifi" to true)
    private val bad = mapOf("wifi" to false)
    private val mobile = mapOf("mobile" to true)

    /** Followed until [body] is done. [answers]: what the library says, one call after the other; 0 once they're used up. */
    private class Followed(private val scope: TestScope, answers: List<Int>, cuts: Boolean = false) {
        private val left = ArrayDeque(answers)
        private val networks = Channel<Map<String, Boolean>>(Channel.UNLIMITED)
        /** The times at which the library was told. */
        val calls = mutableListOf<Long>()
        val job = scope.launch { followNetworks(networks.receiveAsFlow(), cuts) { calls += scope.currentTime; left.removeFirstOrNull() ?: 0 } }

        fun now(there: Map<String, Boolean>) { networks.trySend(there); scope.runCurrent() }
        fun after(ms: Long) { scope.advanceTimeBy(ms); scope.runCurrent() }
    }

    private fun follow(vararg answers: Int, body: Followed.() -> Unit) = runTest {
        val f = Followed(this, answers.toList())
        f.body()
        f.job.cancel()
    }

    @Test fun whatItWasStartedOnIsNotToldOf() = follow {
        now(wifi); after(60_000)
        assertEquals(emptyList(), calls)
    }

    @Test fun anotherNetworkIsToldOfOnce() = follow {
        now(wifi); after(2_000)
        now(mobile); after(999)
        assertEquals(emptyList(), calls)
        after(60_000)
        assertEquals(listOf(3_000L), calls)
    }

    @Test fun changesThatComeTogetherAreOne() = follow {
        now(wifi); after(2_000)
        now(bad); after(500)
        now(wifi + mobile); after(500)
        now(mobile); after(60_000)
        assertEquals(listOf(4_000L), calls)
    }

    @Test fun aChangeThatIsBackWithinTheQuietIsNone() = follow {
        now(wifi); after(2_000)
        now(mobile); after(500)
        now(wifi); after(60_000)
        assertEquals(emptyList(), calls)
    }

    @Test fun aFailureIsTriedAgainUntilItWorks() = follow(-1, -5, -1, 0) {
        now(wifi); after(2_000)
        now(mobile); after(60_000)
        assertEquals(listOf(3_000L, 8_000L, 13_000L, 18_000L), calls)
    }

    // (without new sockets nothing goes out, also on the network that the library was last told of)
    @Test fun afterAFailureTheNetworkItWasToldOfBeforeIsToldOfAgain() = follow(-5) {
        now(wifi); after(2_000)
        now(bad); after(1_000)
        now(wifi); after(60_000)
        assertEquals(listOf(3_000L, 4_000L), calls)
    }

    @Test fun theTryingGoesOnWhenThatOneFailsToo() = follow(-1, -1, -1) {
        now(wifi); after(2_000)
        now(bad); after(2_000)
        now(wifi); after(60_000)
        assertEquals(listOf(3_000L, 5_000L, 10_000L, 15_000L), calls)
    }

    @Test fun afterAFailureWithNoNetworkInBetweenItIsTriedWhenOneIsBack() = follow(-1) {
        now(wifi); after(2_000)
        now(mobile); after(1_000)
        now(emptyMap()); after(60_000)
        assertEquals(listOf(3_000L), calls)
        now(wifi); after(60_000)
        assertEquals(listOf(3_000L, 64_000L), calls)
    }

    @Test fun noCallAfterTheTunnelIsDown() = follow(-1) {
        now(wifi); after(2_000)
        now(mobile); after(1_000)
        job.cancel()
        now(wifi); after(60_000)
        assertEquals(listOf(3_000L), calls)
    }

    @Test fun aTunnelThatIsGoneIsNotAskedAgain() = follow(Native.NONE, Native.ENDED) {
        now(wifi); after(2_000)
        now(mobile); after(60_000)
        assertEquals(1, calls.size)
        now(wifi + mobile); after(60_000)
        assertEquals(2, calls.size)
    }

    @Test fun noNetworkIsNotToldOf() = follow {
        now(wifi); after(2_000)
        now(emptyMap()); after(60_000)
        assertEquals(emptyList(), calls)
        now(mobile); after(60_000)
        assertEquals(1, calls.size)
    }

    // ---- where being told cuts every connection

    private fun cut(vararg answers: Int, body: Followed.() -> Unit) = runTest {
        val f = Followed(this, answers.toList(), cuts = true)
        f.body()
        f.job.cancel()
    }

    @Test fun cuttingWaitsForTheNetworksToSettle() = cut {
        now(wifi); after(3_000)
        now(emptyMap()); after(300)
        now(mapOf("mobile" to false)); after(1_500)
        now(mobile); after(1_999)
        assertEquals(emptyList(), calls)
        after(60_000)
        assertEquals(listOf(6_800L), calls)
    }

    @Test fun theSameOnlyNetworkIsNoReasonToCut() = cut {
        now(bad); after(3_000)
        now(wifi); after(60_000)
        now(bad); after(60_000)
        now(emptyMap()); after(5_000)
        now(wifi); after(60_000)
        assertEquals(emptyList(), calls)
        now(mobile); after(60_000)
        assertEquals(1, calls.size)
    }

    @Test fun afterAFailureTheSameNetworkIsAReason() = cut(-5) {
        now(wifi); after(3_000)
        now(mobile); after(2_000)
        now(mapOf("mobile" to false)); after(60_000)
        assertEquals(listOf(5_000L, 7_000L), calls)
    }
}
