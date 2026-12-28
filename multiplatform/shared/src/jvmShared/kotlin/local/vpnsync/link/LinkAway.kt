// What is decided about the connection while no screen of the app is open. The phone's own code (androidApp) only asks here.
package local.vpnsync.link

import local.vpnsync.platform.Prefs

/**
 * Whether the device itself has started since this was last asked, by Android's [count] of its starts, kept under [key].
 * BOOT_COMPLETED also comes when nothing has started (an app that was stopped and is opened again), and the app may be opened
 * before it comes. Not known, right after the first install or an update from a version that didn't keep it: no.
 */
fun startedSince(prefs: Prefs, key: String, count: Int): Boolean {
    val before = prefs.string(key)
    val now = count.toString()
    if (before != now) prefs.setString(key, now)
    return before != null && before != now
}
