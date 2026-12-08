package local.vpnsync.platform

import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class JsonFilePrefsTest {
    @Test fun keepsValuesAcrossOpens() {
        val f = Files.createTempDirectory("prefs").resolve("prefs.json").toFile()
        val p = JsonFilePrefs(f)
        p.setString("chosenServer", "Tokyo"); p.setInt("usageWarnAt", 80); p.setBool("lockEnabled", false)
        val q = JsonFilePrefs(f)
        assertEquals("Tokyo", q.string("chosenServer")); assertEquals(80, q.int("usageWarnAt")); assertEquals(false, q.bool("lockEnabled"))
        q.remove("chosenServer")
        assertNull(JsonFilePrefs(f).string("chosenServer"))
    }

    @Test fun aBrokenFileIsEmpty() {
        val f = Files.createTempFile("prefs", ".json").toFile().apply { writeText("{not json") }
        assertEquals(emptySet(), JsonFilePrefs(f).keys())
    }
}
