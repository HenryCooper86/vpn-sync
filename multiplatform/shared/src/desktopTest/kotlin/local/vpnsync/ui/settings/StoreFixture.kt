package local.vpnsync.ui.settings

import kotlinx.coroutines.Dispatchers
import local.vpnsync.platform.MemoryPlatform
import local.vpnsync.store.FakeConnector
import local.vpnsync.store.Store
import local.vpnsync.store.TestKeys

/**
 * A store that isn't the demo, on the tests' fake connector (it shows a host key, logs in, answers commands from a
 * script) and a memory platform, with its work done where it is called from (Unconfined), so a test sees the result
 * of a tap without waiting.
 */
class StoreFixture(os: String = "test") {
    val connector = FakeConnector()
    val platform = MemoryPlatform(os = os).apply { prefs.setBool("lockEnabled", false) }
    val store = Store(demo = false, platform = platform, connector = connector, io = Dispatchers.Unconfined, main = Dispatchers.Unconfined)
    /** A private key the app accepts. */
    val key: String get() = TestKeys.clientPEM

    init { connector.answers["vpn-update status"] = local.vpnsync.store.ok("") }

    fun close() = store.end()
}
