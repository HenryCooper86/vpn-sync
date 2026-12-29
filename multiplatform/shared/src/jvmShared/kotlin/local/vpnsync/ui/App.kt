// The app's root: the theme, sheets, the lock, files opened or dropped, and the servers — a list then a server on a
// phone, a sidebar beside the server on a wide window (tablet, desktop), as the iPhone and iPad apps do.
package local.vpnsync.ui

import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.focusable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.width
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.dp
import local.vpnsync.platform.Platforms
import local.vpnsync.store.Store
import local.vpnsync.store.startImport
import local.vpnsync.tr
import local.vpnsync.ui.devices.openScannedTv
import local.vpnsync.ui.server.ServerPage
import local.vpnsync.ui.servers.ServersList
import local.vpnsync.ui.settings.LockScreen
import local.vpnsync.ui.settings.WelcomeScreen
import local.vpnsync.ui.settings.openImport

/**
 * One store for the process: Android's activity comes and goes (rotation, a picker), the store stays.
 *
 * "Try It With Sample Servers" swaps it for a store of made-up servers, and "Leave the Sample" for a real one again.
 * The sample's store keeps its settings, keys and files in memory (Store with demo = true), so nothing of one reaches the
 * other. Which one it is isn't kept: a new start is the real app (unless it was started as a demo, for pictures and tests).
 */
object AppStore {
    private var store: Store? by mutableStateOf(null)
    private var startedAsDemo = false
    /** What the platform says about a VPN being on (Android); every store gets it. */
    var vpnOn: () -> Boolean = { false }
        set(v) { field = v; store?.vpnOn = v }
    /** This device's own connection (the platform makes it, once); it stays while the sample is open, which doesn't get it. */
    var thisDevice: local.vpnsync.link.ThisDevice? = null
        set(v) { field = v; store?.let(::equip) }

    private fun equip(s: Store) { s.vpnOn = vpnOn; s.thisDevice = thisDevice?.takeIf { !s.demo } }

    /** How a store is made. The tests give their own, on the test's clock and threads, so that none of its work outlives the test. */
    internal var make: (demo: Boolean) -> Store = { Store(demo = it) }
    /** As at the start of the process (for the tests: what one made is nothing to the next). */
    internal fun forget() { store = null; startedAsDemo = false; make = { Store(demo = it) } }

    /** The store now; read in a composable, it makes that recompose when the store is swapped. */
    fun get(demo: Boolean = false): Store = store ?: make(demo).also { equip(it); store = it; startedAsDemo = demo }

    /** The sample was chosen in the app (a demo from the start has no way out of it). */
    val inSample: Boolean get() = store?.demo == true && !startedAsDemo

    fun trySample() { if (store?.demo == false) swap(sample = true) }
    fun leaveSample() { if (inSample) swap(sample = false) }

    private fun swap(sample: Boolean) {
        val old = store ?: return
        old.end()
        // what the sample remembers (a cover site, the second port, a message) is for one visit
        local.vpnsync.model.DemoAnswers.reset()
        val next = make(sample)
        equip(next)
        if (sample) next.language = old.language          // (the words stay as they were; the sample keeps it in memory only)
        store = next
        next.becameActive()
    }
}

/**
 * Which server's page is open (null: a phone shows its list). A phone and a wide window share it, so turning the screen
 * or resizing the window stays on the same server; a wide window also keeps it in Store.chosenServer, for the next start.
 */
class Nav {
    var server by mutableStateOf<String?>(null)

    /** Opens [name]'s page. */
    fun open(store: Store, name: String) { server = name; store.chosenServer = name }

    /** The server a wide window shows: the one open, or the one chosen last time. */
    fun shown(store: Store): String? = server?.takeIf { store.live[it] != null } ?: store.chosenServer
}

/**
 * Keyboard shortcuts of the page on show (Ctrl+1/2/3/R/N on a computer). They're taken at the root, where a key goes
 * whatever has the focus: after a sheet closed, or a click in the sidebar, the focus is not in the page.
 */
class WindowKeys { var handler: ((KeyEvent) -> Boolean)? = null }

val LocalWindowKeys = staticCompositionLocalOf<WindowKeys> { WindowKeys() }

val LocalStore = staticCompositionLocalOf<Store> { error("no store") }
val LocalNav = staticCompositionLocalOf<Nav> { error("no nav") }

@Composable
fun App(store: Store, dark: Boolean = isSystemInDarkTheme(), sheets: Sheets = remember { Sheets() }) {
    VPNSyncTheme(dark) {
        val nav = remember(store) { Nav() }
        val keys = remember { WindowKeys() }
        // (the theme's background and text colours for everything under it: without a Surface, text is black in dark mode)
        Surface(Modifier.fillMaxSize().backdrop(), color = Color.Transparent, contentColor = MaterialTheme.colorScheme.onBackground) {
            val locked = store.locked
            CompositionLocalProvider(LocalStore provides store, LocalNav provides nav, LocalWindowKeys provides keys, LocalCovered provides locked) {
                // Under the lock everything stays as it was (a form keeps what was typed), but none of it is there for a
                // screen reader, and a keyboard's Tab doesn't go into it: the lock only covers what the eye sees.
                // A computer's keys go to what has the focus: with a sheet just closed, or a click on nothing, that's nothing, and
                // the shortcuts would not be heard. So the window keeps the focus itself when nothing in it has.
                val desktop = Platforms.isSet && Platforms.current.os != "android"
                val anchor = remember { FocusRequester() }
                var focused by remember { mutableStateOf(false) }
                LaunchedEffect(desktop, focused, locked, sheets.open) { if (desktop && !focused && !locked && !sheets.open) runCatching { anchor.requestFocus() } }
                val base = Modifier.fillMaxSize().onPreviewKeyEvent { e -> !locked && keys.handler?.invoke(e) == true }
                Box(
                    if (locked) base.clearAndSetSemantics { }.focusProperties { onEnter = { cancelFocusChange() } }.focusGroup()
                    else if (desktop) base.focusRequester(anchor).onFocusChanged { focused = it.hasFocus }.focusable() else base,
                ) {
                SheetHost(sheets) {
                    val sheets = LocalSheets.current
                    LaunchedEffect(store.toast) { store.toast?.let { sheets.toast(it) } }
                    // a .vpnsync file opened from Files, shared to the app or dropped on the window
                    LaunchedEffect(Unit) {
                        Platforms.incoming.collect { f -> if (f != null) { Platforms.incoming.value = null; store.startImport(f) } }
                    }
                    LaunchedEffect(store.pendingImport != null, store.locked) {
                        if (store.pendingImport != null && !store.locked) { sheets.closeAll(); openImport(sheets, store) }
                    }
                    // a TV's QR code (once unlocked: it stays in incomingLink until then)
                    val link by Platforms.incomingLink.collectAsState()
                    LaunchedEffect(link, store.locked) {
                        val l = link
                        if (l != null && !store.locked) { Platforms.incomingLink.value = null; openScannedTv(sheets, store, l) }
                    }
                    when {
                        store.servers.isEmpty() -> WelcomeScreen(store)
                        LocalWide.current -> ServersSplit(store, nav)
                        else -> ServersStack(store, nav)
                    }
                }
                }
                if (locked) LockScreen(store)              // over everything, sheets too
            }
        }
    }
}

/** A phone: the list, then a server's page (Back returns). */
@Composable
private fun ServersStack(store: Store, nav: Nav) {
    val name = nav.server
    val live = name?.let { store.live[it] }
    if (name != null && live != null) {
        BackPress { nav.server = null }
        ServerPage(store, name, live, onBack = { nav.server = null })
    } else {
        ServersList(store, selected = null, onOpen = { nav.open(store, it) })
    }
}

/** A wide window: the servers in a sidebar beside the chosen server, as on the iPad. */
@Composable
private fun ServersSplit(store: Store, nav: Nav) {
    val chosen = nav.shown(store)
    // (so a phone's page is this one when the window narrows again)
    LaunchedEffect(chosen) { if (nav.server != chosen) nav.server = chosen }
    val live = chosen?.let { store.live[it] }
    Row(Modifier.fillMaxSize()) {
        Box(Modifier.width(360.dp).fillMaxHeight()) { ServersList(store, selected = chosen, onOpen = { nav.open(store, it) }) }
        VerticalDivider()
        Box(Modifier.weight(1f).fillMaxHeight()) {
            // (a page of its own for each server: a selection or a tab's state never carries over to another)
            if (chosen != null && live != null) key(chosen) { ServerPage(store, chosen, live, onBack = null) }
            else Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(tr("Choose a server in the sidebar."), color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}
