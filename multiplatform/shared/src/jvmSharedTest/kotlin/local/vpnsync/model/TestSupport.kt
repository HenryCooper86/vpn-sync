package local.vpnsync.model

import java.io.File
import java.util.Locale
import java.util.TimeZone
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.assertEquals
import local.vpnsync.Strings

/** The Swift tests' check(): what it was, what came out, what was expected. */
fun <T> check(what: String, got: T, expected: T) = assertEquals(expected, got, what)

/** The repository folder (the one with shared/Localizable.xcstrings), as StringsTest finds it. */
val repoRoot: File = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "shared/Localizable.xcstrings").exists() }

/** tests/parity/<name>, shared with vpn-sync's own tests and the Swift tests. */
fun parity(name: String): File = File(repoRoot, "tests/parity/$name")

/** The three time zones tests/test_shared.sh runs the Swift tests in. */
val testZones = listOf("Asia/Shanghai", "America/Santiago", "Pacific/Kiritimati")

/** Runs `block` once in each of the three zones, and puts the default zone back. */
fun inZones(block: (String) -> Unit) {
    val saved = TimeZone.getDefault()
    try {
        for (z in testZones) {
            TimeZone.setDefault(TimeZone.getTimeZone(z))
            try { block(z) } catch (e: Throwable) { throw AssertionError("in $z: ${e.message}", e) }
        }
    } finally { TimeZone.setDefault(saved) }
}

/** English words and numbers, and the settings at their defaults, whatever machine this runs on. */
abstract class ModelTest {
    private var savedLanguage = Strings.language
    private var savedLocale: java.util.Locale? = null
    private var savedZone: TimeZone = TimeZone.getDefault()

    @BeforeTest fun english() {
        savedLanguage = Strings.language; savedLocale = fixedFormatLocale; savedZone = TimeZone.getDefault()
        Strings.language = Strings.Language.English
        formatLocale = Locale.US
        rateUnit = "bytes"
        usageWarnAt = 80
    }
    @AfterTest fun restore() {
        Strings.language = savedLanguage
        fixedFormatLocale = savedLocale
        TimeZone.setDefault(savedZone)
        rateUnit = "bytes"
        usageWarnAt = 80
    }
}
