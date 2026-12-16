package local.vpnsync.store

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import local.vpnsync.cloud.CloudRequest
import local.vpnsync.cloud.CloudResponse
import local.vpnsync.cloud.CloudTransport

/** What the app asks GitHub, and when: the answers are the test's own. */
@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class NewVersionTest : StoreTest() {
    /** Answers from a list (the last one stays); a null answer is a network failure. */
    class Releases(vararg answers: String?) : CloudTransport {
        val asked = mutableListOf<CloudRequest>()
        var answers = answers.toList()
        override suspend fun send(request: CloudRequest): CloudResponse {
            asked += request
            val a = if (answers.size > 1) answers.first().also { answers = answers.drop(1) } else answers.firstOrNull()
            a ?: throw java.io.IOException("no network")
            return CloudResponse(200, a.toByteArray())
        }
    }
    private fun tag(t: String) = """{"tag_name":"$t","name":"x","html_url":"https://evil.example/","body":"hi"}"""

    private fun TestScope.newStore(releases: CloudTransport, mine: String = "1.11.1", demo: Boolean = false): Store =
        Store(demo = demo, platform = platform, connector = connector, clock = { start.plusMillis(testScheduler.currentTime) },
            io = kotlinx.coroutines.Dispatchers.Main, main = kotlinx.coroutines.Dispatchers.Main,
            cloudTransport = releases, appVersion = { mine })

    @Test fun asksOnlyForTheNumberAndSendsNothingOfTheUser() = storeTest {
        val r = Releases(tag("v1.12.0"))
        val s = newStore(r)
        try {
            s.checkLatest()
            val q = r.asked.single()
            assertEquals("GET", q.method)
            assertEquals("https://api.github.com/repos/HenryCooper86/vpn-sync/releases/latest", q.url)
            assertEquals(setOf("Accept", "User-Agent"), q.headers.keys)
            assertEquals("VPN Sync", q.headers["User-Agent"])
            assertNull(q.body)
            assertEquals("1.12.0", s.newVersion)
        } finally { s.end() }
    }

    @Test fun onlyOncePerDay() = storeTest {
        val r = Releases(tag("v1.12.0"), tag("v1.13.0"))
        val s = newStore(r)
        try {
            s.checkLatest(); s.checkLatest()
            advanceTimeBy(23 * 3600_000L)
            s.checkLatest()
            assertEquals(1, r.asked.size)
            assertEquals("1.12.0", s.newVersion)
            advanceTimeBy(2 * 3600_000L)
            s.checkLatest()
            assertEquals(2, r.asked.size)
            assertEquals("1.13.0", s.newVersion)
        } finally { s.end() }
    }

    @Test fun theDayIsKeptAcrossStarts() = storeTest {
        val r = Releases(tag("v1.12.0"))
        newStore(r).also { it.checkLatest(); it.end() }
        val again = newStore(r)
        try {
            assertEquals("1.12.0", again.newVersion, "the last answer stands at the start")
            again.checkLatest()
            assertEquals(1, r.asked.size)
        } finally { again.end() }
    }

    @Test fun theLoopAsksOnceADayWhileTheAppIsOpen() = storeTest {
        val r = Releases(tag("v1.12.0"))
        val s = newStore(r)
        try {
            s.becameActive(); runCurrent()
            assertEquals(1, r.asked.size)
            advanceTimeBy(23 * 3600_000L); assertEquals(1, r.asked.size)
            advanceTimeBy(2 * 3600_000L); assertEquals(2, r.asked.size)
        } finally { s.end() }
    }

    @Test fun offMeansNoRequestAndNoNotice() = storeTest {
        val r = Releases(tag("v1.12.0"))
        val s = newStore(r)
        try {
            s.checkLatest()
            assertEquals("1.12.0", s.newVersion)
            s.setCheckNewVersions(false)
            assertNull(s.newVersion, "the notice goes with the switch")
            advanceTimeBy(48 * 3600_000L)
            s.checkLatest(); s.becameActive(); runCurrent()
            advanceTimeBy(48 * 3600_000L)
            assertEquals(1, r.asked.size)
            // and it stays off after a restart
            s.end()
            val again = newStore(r)
            try { assertNull(again.newVersion); again.checkLatest(); assertEquals(1, r.asked.size) } finally { again.end() }
        } finally { s.end() }
    }

    @Test fun turningItOnAsksIfADayHasPassed() = storeTest {
        platform.prefs.setBool("checkNewVersions", false)
        val r = Releases(tag("v1.12.0"))
        val s = newStore(r)
        try {
            s.becameActive(); runCurrent()
            assertEquals(0, r.asked.size)
            s.setCheckNewVersions(true); runCurrent()
            assertEquals(1, r.asked.size)
            assertEquals("1.12.0", s.newVersion)
        } finally { s.end() }
    }

    @Test fun anAnswerThatArrivesAfterTheSwitchWentOffIsNotKept() = storeTest {
        lateinit var s: Store
        s = newStore(object : CloudTransport {
            // (the person turns it off while the request is out)
            override suspend fun send(request: CloudRequest): CloudResponse { s.setCheckNewVersions(false); return CloudResponse(200, tag("v1.12.0").toByteArray()) }
        })
        try {
            s.checkLatest()
            assertNull(s.newVersion)
            assertNull(platform.prefs.string("newestVersionSeen"))
        } finally { s.end() }
    }

    @Test fun theSampleNeverAsks() = storeTest {
        val r = Releases(tag("v1.12.0"))
        val s = newStore(r, demo = true)
        try {
            s.checkLatest(); s.becameActive(); runCurrent()
            advanceTimeBy(48 * 3600_000L)
            assertEquals(0, r.asked.size)
            assertNull(s.newVersion)
        } finally { s.end() }
    }

    @Test fun theSampleShowsNoNoticeEvenWithAnAnswerKept() = storeTest {
        val real = newStore(Releases(tag("v1.12.0")))
        real.checkLatest()
        val sample = newStore(Releases(tag("v1.12.0")), demo = true)
        try { assertNull(sample.newVersion) } finally { real.end(); sample.end() }
    }

    @Test fun anUnknownOwnVersionNeverAsks() = storeTest {
        val r = Releases(tag("v1.12.0"))
        val s = newStore(r, mine = "")
        try {
            s.checkLatest(); s.becameActive(); runCurrent()
            assertEquals(0, r.asked.size)
            assertNull(s.newVersion)
        } finally { s.end() }
    }

    @Test fun inTheBackgroundItDoesNotAsk() = storeTest {
        val r = Releases(tag("v1.12.0"))
        val s = newStore(r)
        try {
            s.wentToBackground()
            s.checkLatest()
            assertEquals(0, r.asked.size)
        } finally { s.end() }
    }

    @Test fun aFailureIsSilentAndKeepsTheLastAnswer() = storeTest {
        val r = Releases(tag("v1.12.0"), null)
        val s = newStore(r)
        try {
            s.checkLatest()
            advanceTimeBy(25 * 3600_000L)
            s.checkLatest()
            assertEquals(2, r.asked.size)
            assertEquals("1.12.0", s.newVersion, "the last answer stays")
            assertNull(s.toast)
            // (and a day is a day, also after a failure)
            s.checkLatest()
            assertEquals(2, r.asked.size)
        } finally { s.end() }
    }

    @Test fun badAnswersAreIgnored() = storeTest {
        val bad = listOf("not json", "[]", "{}", """{"tag_name":5}""", """{"tag_name":null}""", """{"tag_name":"latest"}""",
            """{"tag_name":"v9.9.9-evil"}""", """{"tag_name":"1.2.3\n"}""", tag("1." + "9".repeat(50_000)), "")
        for (b in bad) {
            platform.prefs.values.clear()
            val s = newStore(Releases(b))
            try { s.checkLatest(); assertNull(s.newVersion, "took: ${b.take(60)}") } finally { s.end() }
        }
        // a failing status
        val s = newStore(object : CloudTransport { override suspend fun send(request: CloudRequest) = CloudResponse(403, tag("v1.12.0").toByteArray()) })
        try { platform.prefs.values.clear(); s.checkLatest(); assertNull(s.newVersion) } finally { s.end() }
    }

    @Test fun noNoticeWhenNotNewer() = storeTest {
        for (tagged in listOf("v1.11.1", "v1.11.0", "v1.9.0", "v1.11")) {
            platform.prefs.values.clear()
            val s = newStore(Releases(tag(tagged)))
            try { s.checkLatest(); assertNull(s.newVersion, tagged) } finally { s.end() }
        }
        platform.prefs.values.clear()
        val s = newStore(Releases(tag("v1.10.0")), mine = "1.9.0")
        try { s.checkLatest(); assertEquals("1.10.0", s.newVersion) } finally { s.end() }
    }

    @Test fun anOlderAppForgetsTheNoticeOnceItIsUpdated() = storeTest {
        newStore(Releases(tag("v1.12.0"))).also { it.checkLatest(); it.end() }
        val updated = newStore(Releases(tag("v1.12.0")), mine = "1.12.0")
        try { assertNull(updated.newVersion) } finally { updated.end() }
    }

    @Test fun dismissingHidesThatVersionOnly() = storeTest {
        val r = Releases(tag("v1.12.0"), tag("v1.13.0"))
        val s = newStore(r)
        try {
            s.checkLatest()
            s.dismissNewVersion()
            assertNull(s.newVersion)
            // it stays hidden after a restart
            val again = newStore(r)
            try { assertNull(again.newVersion) } finally { again.end() }
            advanceTimeBy(25 * 3600_000L)
            s.checkLatest()
            assertEquals("1.13.0", s.newVersion, "a later version shows again")
        } finally { s.end() }
    }
}
