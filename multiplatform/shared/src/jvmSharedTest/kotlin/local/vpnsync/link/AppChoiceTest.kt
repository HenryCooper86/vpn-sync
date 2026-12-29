package local.vpnsync.link

import kotlin.test.Test
import kotlin.test.assertEquals
import local.vpnsync.platform.MemoryPrefs

/** What was chosen about the apps, and what the tunnel is told. */
class AppChoiceTest {
    private val prefs = MemoryPrefs()

    @Test fun allAppsUnlessChosenElse() {
        val c = AppChoice(prefs)
        assertEquals(AppMode.All, c.mode); assertEquals(LinkOptions(), c.options())
        c.toggle("org.a")                    // (there's no list to tick then)
        assertEquals(emptySet(), c.only + c.except)
    }

    @Test fun eachModeHasItsOwnListAndIsKept() {
        val c = AppChoice(prefs)
        c.choose(AppMode.Only); c.toggle("org.b"); c.toggle("org.a"); c.toggle("org.b")
        assertEquals(LinkOptions(only = setOf("org.a")), c.options())
        c.choose(AppMode.Except); c.toggle("org.c")
        assertEquals(LinkOptions(except = setOf("org.c")), c.options())
        c.choose(AppMode.All)
        assertEquals(LinkOptions(), c.options())
        val again = AppChoice(prefs)
        assertEquals(AppMode.All, again.mode); assertEquals(setOf("org.a"), again.only); assertEquals(setOf("org.c"), again.except)
        again.choose(AppMode.Only)
        assertEquals(AppMode.Only, AppChoice(prefs).mode); assertEquals(setOf("org.a"), again.chosen)
    }

    @Test fun anEmptyOnlyListIsNotNoAppAtAll() {
        val c = AppChoice(prefs); c.choose(AppMode.Only)
        val conf = profile("203.0.113.7", "a note")
        assertEquals(conf, LinkProfile.withApps(conf, c.options(), "me") { true })
    }
}
