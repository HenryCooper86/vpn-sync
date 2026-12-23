package local.vpnsync.model

import kotlin.test.Test
import kotlin.test.assertEquals
import local.vpnsync.Strings

/** The cases of tests/test_shared.swift ("auto:"). */
class AutoConnectTest {
    private fun on(mode: AutoConnect.Mode, vararg wifi: String) = AutoConnect.day(mode, wifi.toList()).map { it.on }

    @Test fun rules() {
        val was = Strings.language
        Strings.language = Strings.Language.English
        try {
            assertEquals(listOf("away,always,mobile", "away,always", "always", ""),
                listOf(DeviceKind.iphone, DeviceKind.mac, DeviceKind.androidPhone, DeviceKind.appleTV).map { k -> AutoConnect.modes(k).joinToString(",") { it.name } })
            assertEquals(listOf(false, true, false, true), on(AutoConnect.Mode.away, "Home", "Office-5G"))
            assertEquals(listOf(false, true, true, true), on(AutoConnect.Mode.away, "Home"))
            assertEquals(listOf(true, true, true, true), on(AutoConnect.Mode.always, "Home"))
            assertEquals(listOf(false, true, false, false), on(AutoConnect.Mode.mobile))
            assertEquals(false, AutoConnect.ready(AutoConnect.Mode.away, emptyList()))
            assertEquals(true, AutoConnect.ready(AutoConnect.Mode.away, listOf("Home")))
            assertEquals(true, AutoConnect.ready(AutoConnect.Mode.always, emptyList()))
            for (n in listOf("Home", " Café 5G ", "a'b\"$" + "c", "", "a".repeat(32))) assertEquals(null, AutoConnect.problem(n, listOf("home")), n)
            for (n in listOf("home ", "a\tb", "咖".repeat(11))) assertEquals(false, AutoConnect.problem(n, listOf("home")) == null, n)
            assertEquals("That's as many as fit.", AutoConnect.problem("x", (0 until 20).map { "$it" }))
        } finally { Strings.language = was }
    }

    @Test fun theCommand() {
        val (words, stdin) = AutoConnect.command("pad", AutoConnect.Mode.away, listOf("Home", "Office 5G"))
        assertEquals("invite pad --hours 24 --auto away", words.joinToString(" "))
        assertEquals("Home\nOffice 5G\n", stdin.decodeToString())
        assertEquals("", AutoConnect.command("pad", AutoConnect.Mode.mobile, listOf("Home")).second.decodeToString())
    }

    @Test fun toolsFromBeforeAutoAreTooOld() {
        fun answer(code: Int, err: String) = CommandResult(code, ByteArray(0), err)
        assertEquals(true, answer(1, "vpn-sub: unknown option: --auto").tooOld("vpn-sub", "invite"))
        assertEquals(false, answer(1, "vpn-sub: no device named 'x'").tooOld("vpn-sub", "invite"))
        assertEquals(false, answer(1, "vpn-sub: unknown option: --auto").tooOld("vpn-sub", "status"))
    }
}
