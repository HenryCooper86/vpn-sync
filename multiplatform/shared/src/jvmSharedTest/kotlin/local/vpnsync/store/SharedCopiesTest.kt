package local.vpnsync.store

import java.io.File
import java.nio.file.Files
import kotlin.test.Test
import kotlinx.coroutines.ExperimentalCoroutinesApi
import local.vpnsync.model.check

/** The copies made for a share sheet go once they're old enough that nothing reads them any more. */
@OptIn(ExperimentalCoroutinesApi::class)
class SharedCopiesTest : StoreTest() {
    @Test fun oldOnesGoWhenTheAppIsLeftOrReturnedTo() = storeTest {
        val s = store()
        val dir = Files.createTempDirectory("vpnsync-share").toFile()
        platform.sharedDir = dir
        fun copy(name: String, age: Long) = File(dir, name).apply { writeText("key"); setLastModified(System.currentTimeMillis() - age) }
        val old = copy("old.conf", 700_000); val new = copy("new.conf", 1_000)
        s.becameActive()
        check("returned to", listOf(old.exists(), new.exists()), listOf(false, true))
        val another = copy("another.conf", 700_000)
        s.wentToBackground()
        check("left", listOf(another.exists(), new.exists()), listOf(false, true))
        dir.deleteRecursively()
    }
}
