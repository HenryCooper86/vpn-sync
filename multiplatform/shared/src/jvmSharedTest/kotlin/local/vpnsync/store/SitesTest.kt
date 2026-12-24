package local.vpnsync.store

import kotlin.test.Test
import kotlin.test.assertFailsWith
import local.vpnsync.model.ServerSites
import local.vpnsync.model.StoreError
import local.vpnsync.model.check
import local.vpnsync.model.toolsTooOld

/** Choose Sites on a fake server: what is sent, subscriptions off, old tools, an answer that isn't one. */
@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class SitesTest : StoreTest() {
    private fun asked() = connector.opened.flatMap { it.runs }.filter { "vpn-sub sites" in it }
    private suspend fun kotlinx.coroutines.test.TestScope.tokyo(): Store = store().also { it.importExported(listOf(exported("Tokyo"))) }

    @Test fun readAndChanged() = storeTest {
        val s = tokyo()
        connector.answers["vpn-sub sites"] = ok("SITES\tbut\tserver\nSITE\t@cn\n")
        check("read", s.sites("Tokyo", "alex's phone").groups, setOf(ServerSites.Group.cn))
        check("the command", asked().last(), "sudo -n /usr/local/sbin/vpn-sub sites 'alex'\\''s phone'")
        s.sites("Tokyo", "pixel", ServerSites(ServerSites.Mode.only, setOf(ServerSites.Group.ai, ServerSites.Group.cn), listOf("bank.example.com")))
        check("sent", asked().last(), "sudo -n /usr/local/sbin/vpn-sub sites 'pixel' 'only' '@cn' '@ai' 'bank.example.com'")
        s.sites("Tokyo", "pixel", ServerSites(ServerSites.Mode.everything, own = listOf("a.com")))
        check("everything", asked().last(), "sudo -n /usr/local/sbin/vpn-sub sites 'pixel' 'everything'")
    }

    @Test fun saysWhyNot() = storeTest {
        val s = tokyo()
        suspend fun why() = assertFailsWith<StoreError.Failed> { s.sites("Tokyo", "pixel") }.reason
        connector.answers["vpn-sub sites"] = ok("", 66, "vpn-sub: subscriptions are off\n")
        check("off", ServerSites.off(why()), true)
        connector.answers["vpn-sub sites"] = ok("", 64, "usage: vpn-sub status | link NAME | rotate NAME\n")
        check("an older tool", why(), toolsTooOld("Tokyo"))
        connector.answers["vpn-sub sites"] = ok("", 127, "sudo: /usr/local/sbin/vpn-sub: command not found\n")
        check("no tool", why(), toolsTooOld("Tokyo"))
        connector.answers["vpn-sub sites"] = ok("", 64, "vpn-sub: not a site or a group: x\n")
        check("refused, in the server's words", why(), "not a site or a group: x")
        connector.answers["vpn-sub sites"] = ok("hello\n")
        check("not an answer", why(), "The server's answer couldn't be read.")
    }
}
