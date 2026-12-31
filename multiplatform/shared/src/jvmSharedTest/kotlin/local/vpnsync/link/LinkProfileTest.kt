package local.vpnsync.link

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import local.vpnsync.tv.WireGuardConf

/** What a person chose about the tunnel, in the profile WireGuard's Android library gets. */
class LinkProfileTest {
    private val conf = profile("203.0.113.7", "a note")
    private fun with(o: LinkOptions, text: String = conf, gone: Set<String> = emptySet()) = LinkProfile.withApps(text, o) { it !in gone }
    private fun lines(s: String) = s.lines().filter { "Applications" in it }

    @Test fun withoutAChoiceItIsTheProfileAsItCame() {
        assertEquals(conf, with(LinkOptions()))
        assertEquals(conf, with(LinkOptions(block = true)))          // (the block is Android's own)
        val own = conf.replace("Address", "ExcludedApplications = org.example\nAddress")
        assertEquals(own, with(LinkOptions(), own))
    }

    @Test fun onlyTheseAppsOrAllButThese() {
        val only = with(LinkOptions(only = setOf("org.b", "org.a")))
        assertEquals(listOf("IncludedApplications = org.a, org.b"), lines(only))
        assertEquals("[Interface]", only.lines()[0]); assertTrue(only.lines()[1].startsWith("Included"))          // (in the part it belongs to)
        assertEquals(conf, only.lines().filter { "Applications" !in it }.joinToString("\n"))
        assertNull(WireGuardConf.problem(only)); assertEquals("203.0.113.7:443", WireGuardConf.endpoint(only))
        assertEquals(listOf("ExcludedApplications = org.a"), lines(with(LinkOptions(except = setOf("org.a")))))
        // (the library refuses both at once)
        assertEquals(listOf("IncludedApplications = org.a"), lines(with(LinkOptions(only = setOf("org.a"), except = setOf("org.b")))))
    }

    @Test fun aChoiceTakesThePlaceOfTheProfilesOwn() {
        val own = conf.replace("[Interface]", "[interface] # mine").replace("Address", "excludedapplications = org.old\nIncludedApplications=org.older\nAddress")
        assertEquals(listOf("IncludedApplications = org.a"), lines(with(LinkOptions(only = setOf("org.a")), own)))
    }

    @Test fun anAppThatIsGoneIsLeftOut() {
        val o = LinkOptions(only = setOf("org.a", "org.gone"))
        assertEquals(listOf("IncludedApplications = org.a"), lines(with(o, gone = setOf("org.gone"))))
        // none left: every app uses the VPN, not none
        assertEquals(conf, with(o, gone = setOf("org.a", "org.gone")))
        assertEquals(conf, with(LinkOptions(except = setOf("org.gone")), gone = setOf("org.gone")))
    }

    @Test fun vpnSyncItselfAlwaysUsesTheVpn() {
        val me = "local.vpnsync.android"
        fun mine(o: LinkOptions, gone: Set<String> = emptySet()) = lines(LinkProfile.withApps(conf, o, me) { it !in gone })
        assertEquals(listOf("IncludedApplications = local.vpnsync.android, org.a"), mine(LinkOptions(only = setOf("org.a"))))
        assertEquals(listOf("ExcludedApplications = org.a"), mine(LinkOptions(except = setOf("org.a", me))))
        // nothing else chosen, or nothing of it there: every app, not VPN Sync alone
        assertEquals(emptyList(), mine(LinkOptions(only = setOf(me))))
        assertEquals(emptyList(), mine(LinkOptions(only = setOf("org.gone")), setOf("org.gone")))
        assertEquals(emptyList(), mine(LinkOptions(except = setOf(me))))
    }

    @Test fun oneChoiceCoversAnotherWhenItTakesAllOfItsApps() {
        fun only(vararg a: String) = LinkProfile.Apps(a.toList(), emptyList())
        fun but(vararg a: String) = LinkProfile.Apps(emptyList(), a.toList())
        for ((held, next) in listOf(but() to but(), but() to but("a"), but() to only("a"), but("a") to but("b", "a"), but("a") to only("b"), only("a", "b") to only("b")))
            assertTrue(held.covers(next), "$held $next")
        for ((held, next) in listOf(but("a") to but(), but("a") to but("b"), but("a") to only("b", "a"), only("a") to but(), only("a") to but("b"), only("a") to only("a", "b")))
            assertFalse(held.covers(next), "$held $next")
    }

    @Test fun aNameThatIsntOneStaysOut() {
        val bad = with(LinkOptions(only = setOf("org.a\nPostUp = rm", "org.b, org.c", "")))
        assertEquals(conf, bad); assertFalse("PostUp" in bad)
    }
}
