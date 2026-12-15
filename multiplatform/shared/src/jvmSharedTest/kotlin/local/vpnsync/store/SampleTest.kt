package local.vpnsync.store

import kotlin.test.Test
import local.vpnsync.model.check
import local.vpnsync.Strings

/**
 * The sample servers ("Try It With Sample Servers") are a Store with demo = true. The real servers, keys, settings and files of
 * the platform must not be read or written by it, and the real store must not see what the sample did.
 */
class SampleTest : StoreTest() {
    private fun files(dir: java.io.File) = dir.walkTopDown().filter { it.isFile }.map { it.name }.toList()

    @Test fun theSampleKeepsToItself() = storeTest {
        // a real store with one server of its own
        val real = store()
        real.importExported(listOf(exported("Mine")))
        real.end()                                                         // (what it does by itself is not what's looked at)
        testScheduler.advanceUntilIdle()
        val prefsBefore = platform.prefs.keys().associateWith { platform.prefs.string(it) }
        val secretsBefore = platform.secrets.values.toMap()

        val sample = store(demo = true)
        check("it shows the made-up servers", sample.servers.map { it.name }.sorted(), listOf("Frankfurt", "Oregon", "Tokyo"))
        check("an import is refused", runCatching { sample.importExported(listOf(exported("Extra"))) }.isFailure, true)
        sample.keychain.setKey(TestKeys.clientPEM, "Tokyo")              // a key saved while looking around
        sample.lockEnabled = true
        sample.warnAt = 50
        sample.language = Strings.Language.Chinese
        sample.reachLog("Tokyo").file.apply { parentFile.mkdirs(); writeText("1\tWi-Fi\tssh,tcp,22,ok\n") }
        testScheduler.advanceUntilIdle()

        check("the platform's settings are as they were", platform.prefs.keys().associateWith { platform.prefs.string(it) }, prefsBefore)
        check("and its keys and tokens", platform.secrets.values.toMap(), secretsBefore)
        check("and its folders hold no file of the sample's", files(platform.dataDir) + files(platform.cacheDir), emptyList<String>())
        check("the sample has its own key", sample.keychain.key("Tokyo") != null, true)

        // leaving: a new real store reads what was saved, and none of the sample
        Strings.language = Strings.Language.English
        val again = store()
        check("the real servers", again.servers.map { it.name }, listOf("Mine"))
        check("the real lock setting", again.lockEnabled, false)
        check("the real warning level", again.warnAt, 80)
        check("the real language", again.language, Strings.Language.System)
    }

    @Test fun leavingTheSampleGoesBackToEmpty() = storeTest {
        val sample = store(demo = true)
        sample.end()
        check("a real store with nothing saved is empty", store().servers.isEmpty(), true)
    }
}
