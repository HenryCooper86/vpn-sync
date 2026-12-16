// What locks the app on a computer besides its start (Windows; see store/ComputerLock.kt): the session was locked
// (Win+L, the lock screen after sleep), the computer slept, or nobody used the app's window for the time chosen in
// Settings (a key, a click or a scroll in it counts). It looks every few seconds on a thread of its own and tells the
// store on the Swing thread.
package local.vpnsync.platform

import java.awt.AWTEvent
import java.awt.Toolkit
import java.awt.event.KeyEvent
import java.awt.event.MouseEvent
import javax.swing.SwingUtilities
import local.vpnsync.store.LockClock
import local.vpnsync.store.Store
import local.vpnsync.store.lockAfterMinutes
import local.vpnsync.store.lockNow

class DesktopLockWatch(
    /** The store now (the sample swaps it). */
    private val store: () -> Store,
    /** Whether the system's session is locked now (Windows: WindowsHello.sessionLocked). */
    private val sessionLocked: () -> Boolean = { WindowsHello.sessionLocked() },
) {
    private val clock = LockClock(System.nanoTime(), System.currentTimeMillis())

    fun start() {
        Toolkit.getDefaultToolkit().addAWTEventListener({ e ->
            if (e.id == KeyEvent.KEY_PRESSED || e.id == MouseEvent.MOUSE_PRESSED || e.id == MouseEvent.MOUSE_WHEEL) synchronized(clock) { clock.used(System.nanoTime()) }
        }, AWTEvent.KEY_EVENT_MASK or AWTEvent.MOUSE_EVENT_MASK or AWTEvent.MOUSE_WHEEL_EVENT_MASK)
        Thread({
            while (true) {
                try { Thread.sleep(EVERY_MS) } catch (_: InterruptedException) { return@Thread }
                look()
            }
        }, "app lock").apply { isDaemon = true }.start()
    }

    /** One look: locks when it's due (on the Swing thread, where the store is changed). */
    internal fun look() {
        val s = store()
        val now = System.nanoTime()
        val locked = sessionLocked()
        SwingUtilities.invokeLater {
            // (time while it's locked isn't time without use: after the unlock it starts again)
            val due = synchronized(clock) {
                if (s.locked) clock.used(now)
                clock.due(now, System.currentTimeMillis(), s.lockAfterMinutes, EVERY_MS) && !s.locked
            }
            if (due || locked) s.lockNow()
        }
    }

    companion object { const val EVERY_MS = 5_000L }
}
