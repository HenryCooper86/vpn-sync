package local.vpnsync

import kotlin.test.Test
import kotlin.test.assertTrue

class SmokeTest {
    @Test fun sshjIsThere() { assertTrue(sshLibrary().isNotEmpty()) }
}
