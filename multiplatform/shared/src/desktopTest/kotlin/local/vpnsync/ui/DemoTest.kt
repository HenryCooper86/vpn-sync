package local.vpnsync.ui

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

class DemoTest {
    @Test fun theDemoIsFilled() = Demo().use { d ->
        val tokyo = d.store.live["Tokyo"]!!
        assertEquals(7, tokyo.devices.size)
        assertNotNull(tokyo.reach, "reach"); assertNotNull(tokyo.speed, "speed " + tokyo.speedError); assertNotNull(tokyo.lastCheck, "check " + tokyo.checkError)
        assertNotNull(d.store.allowances["Tokyo"]); assertNotNull(d.extras.upkeep)
        assertTrue(tokyo.history.size >= 3)
        // the frame draws (the screens themselves are stubs until they're written)
        assertTrue(snapshot("app-phone") { App(d.store) }.length() > 1000)
        assertTrue(snapshot("app-wide", width = 1100, height = 760) { App(d.store) }.length() > 1000)
    }
}
