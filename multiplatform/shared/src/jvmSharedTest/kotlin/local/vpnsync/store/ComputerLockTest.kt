package local.vpnsync.store

import kotlin.test.Test
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import local.vpnsync.model.check
import local.vpnsync.platform.MemoryPlatform
import local.vpnsync.platform.Platform

/** The test platform as a Windows computer whose question says why it didn't unlock. */
class ComputerPlatform(val base: MemoryPlatform, override val os: String = "windows", override val canLock: Boolean = true) : Platform by base {
    var problem: String? = null
    override val unlockProblem: String? get() = problem
    /** What Settings hears when it asks whether the lock can be turned on. */
    var unavailable: String? = null
    override suspend fun lockUnavailable(): String? = unavailable
}

/** The app lock on a computer (ComputerLock.kt): off at first, turning it off asks, what locks it, and its clock. */
class ComputerLockTest : StoreTest() {
    private val computer = ComputerPlatform(platform)

    private fun TestScope.computerStore(): Store {
        platform.prefs.setString("servers", """[{"name":"Tokyo","host":"203.0.113.1","user":"ubuntu","port":22,"hostKey":"${TestKeys.hostKey}"}]""")
        return Store(platform = computer, connector = connector, io = kotlinx.coroutines.Dispatchers.Main, main = kotlinx.coroutines.Dispatchers.Main)
    }

    @Test fun offUntilItIsTurnedOnOnAComputerOnAPhoneAsBefore() = storeTest {
        platform.prefs.remove("lockEnabled")
        val s = computerStore()
        check("a computer: off", listOf(s.lockEnabled, s.locked), listOf(false, false))
        s.end()
        val phone = Store(platform = platform, connector = connector, io = kotlinx.coroutines.Dispatchers.Main, main = kotlinx.coroutines.Dispatchers.Main)
        check("a phone: on, as it always was", listOf(phone.lockEnabled, phone.locked), listOf(true, true))
        phone.end()
    }

    @Test fun turningItOnDoesntAskTurningItOffDoes() = storeTest {
        val s = computerStore()
        s.setLock(true); runCurrent()
        check("on, without a question", listOf(s.lockEnabled, platform.unlockAsked), listOf(true, 0))
        platform.unlockAnswer = false
        computer.problem = "Windows Hello isn't set up"
        s.setLock(false); runCurrent()
        check("a no leaves it on, and says why", listOf(s.lockEnabled, platform.unlockAsked, s.lockProblem), listOf(true, 1, "Windows Hello isn't set up"))
        computer.problem = null
        platform.unlockAnswer = true
        s.setLock(false); runCurrent()
        check("a yes turns it off", listOf(s.lockEnabled, platform.unlockAsked, s.lockProblem), listOf(false, 2, null))
        s.end()
    }

    @Test fun aYesFromBeforeItLockedDoesntCount() = storeTest {
        val s = computerStore()
        s.setLock(true)
        // turning it off, and the computer locks while the question is up
        platform.unlockPrompt = CompletableDeferred()
        s.setLock(false); runCurrent()
        s.setLock(false); runCurrent()
        check("asked once while the question is up", platform.unlockAsked, 1)
        s.lockNow()
        platform.unlockPrompt!!.complete(true); runCurrent()
        check("still on, and locked", listOf(s.lockEnabled, s.locked), listOf(true, true))
        // unlocking, and it locks again while the question is up
        platform.unlockPrompt = CompletableDeferred()
        s.unlock(); s.unlock(); runCurrent()
        check("asked once more", platform.unlockAsked, 2)
        s.lockNow()
        platform.unlockPrompt!!.complete(true); runCurrent()
        check("that yes doesn't unlock", s.locked, true)
        platform.unlockPrompt = null
        platform.unlockAnswer = false
        computer.problem = "Too many tries"
        s.unlock(); runCurrent()
        check("a no says why under the lock", listOf(s.locked, s.lockProblem), listOf(true, "Too many tries"))
        platform.unlockAnswer = true
        s.unlock(); runCurrent()
        check("a yes now does", listOf(s.locked, s.lockProblem), listOf(false, null))
        s.end()
    }

    @Test fun lockNowOnlyWhenItCan() = storeTest {
        val s = computerStore()
        s.lockNow()
        check("off: nothing", s.locked, false)
        s.setLock(true)
        s.lockNow()
        check("on: locked, and nothing open", listOf(s.locked, s.portInUse("Tokyo")), listOf(true, null))
        s.end()
        val linux = Store(platform = ComputerPlatform(MemoryPlatform().apply { prefs.setBool("lockEnabled", true); prefs.setString("servers", platform.prefs.string("servers")) }, os = "linux", canLock = false),
            connector = connector, io = kotlinx.coroutines.Dispatchers.Main, main = kotlinx.coroutines.Dispatchers.Main)
        linux.lockNow()
        check("a computer that can't lock never is", linux.locked, false)
        linux.end()
    }

    @Test fun theClock() {
        val sec = 1_000_000_000L
        var now = 0L
        var wall = 1_700_000_000_000L
        val c = LockClock(now, wall)
        /** Looks every 5 seconds for [seconds]: whether any look said to lock. */
        fun looks(seconds: Int, minutes: Int = 5): Boolean {
            var due = false
            repeat(seconds / 5) { now += 5 * sec; wall += 5_000; due = c.due(now, wall, minutes, 5_000) || due }
            return due
        }
        check("in use for 4 minutes", looks(4 * 60), false)
        check("5 minutes without use", looks(60), true)
        c.used(now)
        check("used again", looks(60), false)
        // the computer slept for an hour: the date jumped, a monotonic clock that stands still in sleep (Linux) didn't
        wall += 3_600_000
        check("asleep", looks(5, minutes = 60), true)
        c.used(now)
        // the date set back a day: nothing
        wall -= 86_400_000
        check("the date set back", looks(5, minutes = 60), false)
        // a monotonic clock that counted the sleep (Windows), the date not moved
        now += 3_600 * sec
        check("asleep, on the other clock", looks(5, minutes = 600), true)
        c.used(now)
        check("and quiet after", looks(60, minutes = 600), false)
    }
}
