package local.vpnsync

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

class StringsTest {
    private val repo = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "shared/Localizable.xcstrings").exists() }
    private val catalog = Json.parseToJsonElement(File(repo, "shared/Localizable.xcstrings").readText()).jsonObject["strings"]!!.jsonObject

    private fun zh(key: String): String? =
        (catalog[key] as? JsonObject)?.get("localizations")?.jsonObject?.get("zh-Hans")?.jsonObject
            ?.get("stringUnit")?.jsonObject?.get("value")?.jsonPrimitive?.content

    @Test fun formats() {
        Strings.use(mapOf("Remove %@?" to "删除 %@？", "%lld online" to "%lld 在线"))
        Strings.language = Strings.Language.Chinese
        assertEquals("删除 pixel-8？", tr("Remove %@?", "pixel-8"))
        assertEquals("3 在线", tr("%lld online", 3))
        Strings.language = Strings.Language.English
        assertEquals("3 online", tr("%lld online", 3))
        assertEquals("50% of it", tr("50%% of it"))
        Strings.language = Strings.Language.System
    }

    /** The resource built from the catalog is in the app and has the Chinese. */
    @Test fun loadsTheCatalog() = kotlinx.coroutines.runBlocking {
        Strings.load()
        Strings.language = Strings.Language.Chinese
        assertEquals(zh("Check"), tr("Check"))
        Strings.language = Strings.Language.System
    }

    /**
     * Every tr("…") in the Kotlin code has its Chinese in the catalog, so the apps can't drift apart; or is there on
     * purpose with no translation, which the Apple apps show as it is.
     */
    @Test fun everyStringHasChinese() {
        val call = Regex("""\btr\(\s*"((?:[^"\\]|\\.)*)"""")
        val missing = mutableListOf<String>()
        File(repo, "multiplatform").walkTopDown()
            .filter { it.isFile && it.extension == "kt" && "/build/" !in it.path && "Test" !in it.name }
            .forEach { f ->
                for (m in call.findAll(f.readText())) {
                    val key = m.groupValues[1].replace("\\\"", "\"").replace("\\n", "\n").replace("\\$", "$").replace("\\\\", "\\")
                    // (a key the catalog has with no translations at all — "VPN Sync", "MB/s" — is the same in Chinese, as in the Apple apps)
                    val same = (catalog[key] as? JsonObject)?.let { it["localizations"] == null } == true
                    if (zh(key) == null && !same) missing += "${f.name}: $key"
                }
            }
        assertTrue(missing.isEmpty(), "No Chinese in shared/Localizable.xcstrings for:\n" + missing.joinToString("\n"))
    }
}
