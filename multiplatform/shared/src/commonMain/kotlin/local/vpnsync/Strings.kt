package local.vpnsync

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonPrimitive
import local.vpnsync.resources.Res

/**
 * The app's words, as the Apple apps have them: the English text is the key, and the Chinese comes from
 * shared/Localizable.xcstrings (built into files/zh-Hans.json). Format specifiers are Swift's: %@ for text and
 * %lld for whole numbers, as `String(localized: "… \(x) …")` writes them, so a key here is the catalog's key.
 */
object Strings {
    enum class Language { System, English, Chinese }

    private var zh: Map<String, String> = emptyMap()
    /** Set by Settings; System follows the device. */
    /** Compose state: changing it redraws every screen that shows text. */
    var language: Language by mutableStateOf(Language.System)
    /** The device's language, set at start by the platform (true for zh, zh-Hans, zh-CN…). */
    var systemIsChinese: Boolean by mutableStateOf(false)

    val chinese: Boolean get() = when (language) {
        Language.System -> systemIsChinese
        Language.English -> false
        Language.Chinese -> true
    }

    suspend fun load() {
        zh = parse(Res.readBytes("files/zh-Hans.json").decodeToString())
    }

    fun parse(json: String): Map<String, String> =
        (Json.parseToJsonElement(json) as JsonObject).mapValues { it.value.jsonPrimitive.content }

    /** For tests and previews. */
    fun use(map: Map<String, String>) { zh = map }

    fun lookup(key: String): String = if (chinese) zh[key] ?: key else key

    /** Swift's format specifiers turned into Java's: %@ → %s, %lld/%ld/%d → %d, %1$@ → %1$s. */
    fun javaFormat(s: String): String =
        s.replace(Regex("""%(\d+\$)?(ll|l)?([@d])""")) { m ->
            "%" + m.groupValues[1] + (if (m.groupValues[3] == "@") "s" else "d")
        }

    fun format(key: String, args: Array<out Any?>): String {
        val text = lookup(key)
        if (args.isEmpty()) return text.replace("%%", "%")
        return formatJava(javaFormat(text), args)
    }
}

/** The word or sentence in the app's language: `tr("Remove %@?", name)`. */
fun tr(key: String, vararg args: Any?): String = Strings.format(key, args)

internal expect fun formatJava(format: String, args: Array<out Any?>): String
