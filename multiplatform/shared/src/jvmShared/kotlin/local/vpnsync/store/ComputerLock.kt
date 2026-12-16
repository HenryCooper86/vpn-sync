// The app lock on a computer (as the Mac app's, app/AppLock.swift): off until it's turned on, and turning it off asks
// too. Besides the start it locks when the computer was locked or asleep and after some minutes without use
// (DesktopLockWatch, in desktopMain, tells it). Only Windows can lock (Windows Hello); Linux has no dependable way to ask
// for the user's password without a helper installed as root, so it says so in Settings instead of locking.
// It covers the app's window only and encrypts nothing: the vpn-sync command and the app's files aren't behind it.
package local.vpnsync.store

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import local.vpnsync.tr

/** Locked after this many minutes without use: the choices, and the one it starts with. */
val LOCK_AFTER_CHOICES = listOf(1, 5, 15, 60)
const val LOCK_AFTER_DEFAULT = 15

/** Windows, Linux, and macOS (for development): the lock is theirs, not a phone's. */
val Store.onComputer: Boolean get() = platform.os in setOf("windows", "linux", "macos")

/** Minutes without use before a computer's app locks (Settings). */
var Store.lockAfterMinutes: Int
    get() = prefs.int("lockAfterMinutes")?.takeIf { it in LOCK_AFTER_CHOICES } ?: LOCK_AFTER_DEFAULT
    set(v) = prefs.setInt("lockAfterMinutes", v)

/** Whether the lock is on and can lock here (there are servers, it isn't the sample, the platform has a way). */
val Store.canLockNow: Boolean get() = lockEnabled && servers.isNotEmpty() && !demo && platform.canLock

/**
 * Locks now (a computer was locked or asleep, or unused for a while): the live views stop and the connections close,
 * as on a phone in the background. An answer to an unlock question that is up now no longer counts.
 */
fun Store.lockNow() {
    if (!canLockNow) return
    lockGeneration += 1
    lockProblem = null
    if (locked) return
    locked = true
    goQuiet()
}

/**
 * Settings' switch. On a computer, turning the lock off asks first (whoever is at an unlocked computer can't take it
 * away without Windows Hello); turning it on, and anything on a phone, doesn't.
 */
fun Store.setLock(on: Boolean) {
    if (on || !onComputer || !platform.canLock) { lockEnabled = on; lockProblem = null; return }
    if (unlocking || locked) return
    val gen = lockGeneration
    unlocking = true
    lockProblem = null
    scope.launch {
        val ok = try { platform.unlock(tr("Turn off the app lock")) } catch (e: CancellationException) { throw e } catch (_: Exception) { false }
        unlocking = false
        if (lockGeneration != gen || locked) return@launch       // (it locked meanwhile: that answer doesn't count)
        if (ok) lockEnabled = false else lockProblem = platform.unlockProblem
    }
}

/**
 * When a computer's app locks by itself: after [minutes] without use, counted on a clock that setting the date can't
 * move (System.nanoTime), or after the computer slept: a look that came more than a minute later than it should have,
 * on either clock (nanoTime stands still while Linux sleeps; the date doesn't). A date set forward looks like a sleep
 * and locks; one set back changes nothing.
 */
class LockClock(now: Long, wall: Long) {
    private var lastUse = now
    private var lastNow = now
    private var lastWall = wall

    /** A key, a click or a scroll in the app's window ([now]: System.nanoTime). */
    fun used(now: Long) { lastUse = now }

    /** At each look, every [everyMs] or so: whether to lock now. */
    fun due(now: Long, wall: Long, minutes: Int, everyMs: Long): Boolean {
        val late = everyMs + 60_000
        val slept = (now - lastNow) / 1_000_000 > late || wall - lastWall > late
        lastNow = now
        lastWall = wall
        return slept || now - lastUse >= minutes * 60_000_000_000L
    }
}
