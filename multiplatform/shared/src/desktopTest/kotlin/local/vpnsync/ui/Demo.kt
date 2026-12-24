package local.vpnsync.ui

import java.time.Instant
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import local.vpnsync.model.DemoAnswers
import local.vpnsync.platform.MemoryPlatform
import local.vpnsync.platform.Platforms
import local.vpnsync.store.Store
import local.vpnsync.store.ServerExtras
import local.vpnsync.store.refreshAllowance

/**
 * The demo store for screen pictures: the made-up servers (Tokyo, Frankfurt, Oregon), live, with devices and
 * traffic, the ports' dots, a speed test, a check and the allowance, all on a fixed clock (2026-12-07 10:00 UTC plus
 * the virtual time gone by), so pictures come out the same each run. Close it when done.
 *
 *     Demo().use { d -> snapshot("server") { App(d.store) } }
 */
@OptIn(ExperimentalCoroutinesApi::class)
class Demo(filled: Boolean = true, os: String = "test") : AutoCloseable {
    val dispatcher = StandardTestDispatcher()
    val scope = TestScope(dispatcher)
    val platform = MemoryPlatform(os = os).apply { prefs.setBool("lockEnabled", false) }
    val start: Instant = Instant.parse("2026-12-07T10:00:00Z")
    val store: Store
    /** Tokyo's upkeep, second SSH port and networks, loaded. */
    val extras = ServerExtras()

    init {
        DemoAnswers.reset()
        Platforms.current = platform
        Dispatchers.setMain(dispatcher)
        store = Store(demo = true, platform = platform, clock = { start.plusMillis(dispatcher.scheduler.currentTime) },
            io = dispatcher, main = dispatcher)
        store.becameActive()
        advance(10_000)
        if (filled) {
            run {
                for (l in store.live.values) { l.checkReach(); l.runSpeed(); l.check() }
                for (s in store.servers) store.refreshAllowance(s.name)
                extras.load("Tokyo", store)
            }
        }
    }

    /** Lets the demo's virtual time go on (its speed lines move, events come). */
    fun advance(ms: Long) { dispatcher.scheduler.advanceTimeBy(ms); dispatcher.scheduler.runCurrent() }

    /** Runs something of the store's (a check, a load) to the end. */
    fun run(block: suspend () -> Unit) {
        val job = scope.launch { block() }
        repeat(300) { if (!job.isCompleted) advance(1_000) }
        check(job.isCompleted) { "the demo didn't finish in 5 minutes of its time" }
    }

    override fun close() {
        store.end()
        advance(1_000)
        Dispatchers.resetMain()
        DemoAnswers.reset()
    }
}
