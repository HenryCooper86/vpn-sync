package local.vpnsync.store

import kotlin.test.Test
import local.vpnsync.model.AutoConnect
import local.vpnsync.model.check
import local.vpnsync.model.toolsTooOld

/** The link is made with the trusted names as input, never in the command, and old tools are said to be too old. */
class AutoConnectStoreTest : StoreTest() {
    @Test fun theNamesGoInAsInput() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        connector.answers["vpn-sub invite"] = ok("note\nhttps://198.51.100.1:8446/p/secretsecretsecretsecretsecretsecretsecret1\n")
        val link = s.autoConnectLink("Tokyo", "pad", AutoConnect.Mode.away, listOf("Home", "a'b \$c"))
        check("the link", link, "https://198.51.100.1:8446/p/secretsecretsecretsecretsecretsecretsecret1")
        val run = connector.opened.flatMap { it.runs }.last { "invite" in it }
        check("the command", run, "sudo -n /usr/local/sbin/vpn-sub invite 'pad' --hours 24 --auto away")
        check("over stdin", connector.opened.firstNotNullOfOrNull { it.inputs[run] }?.decodeToString(), "Home\na'b \$c\n")
    }

    @Test fun oldToolsAreSaid() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        connector.answers["vpn-sub invite"] = ok("", 1, "vpn-sub: unknown option: --auto")
        val said = runCatching { s.autoConnectLink("Tokyo", "pad", AutoConnect.Mode.always, emptyList()) }.exceptionOrNull()?.message
        check("said as elsewhere", said, toolsTooOld("Tokyo"))
    }
}
