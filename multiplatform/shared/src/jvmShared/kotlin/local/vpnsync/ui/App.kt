// The app's root: the theme, sheets, the lock, files opened or dropped, and the servers — a list then a server on a
// phone, a sidebar beside the server on a wide window (tablet, desktop), as the iPhone and iPad apps do.
package local.vpnsync.ui

import androidx.compose.foundation.focusGroup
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
import androidx.compose.runtime.key
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.dp
import local.vpnsync.platform.Platforms
import local.vpnsync.store.Store
import local.vpnsync.store.startImport
import local.vpnsync.tr
import local.vpnsync.ui.server.ServerPage
import local.vpnsync.ui.servers.ServersList
import local.vpnsync.ui.settings.LockScreen
import local.vpnsync.ui.settings.WelcomeScreen
import local.vpnsync.ui.settings.openImport

/** One store for the process: Android's activity comes and goes (rotation, a picker), the store stays. */
object AppStore {
    private var store: Store? = null
    fun get(demo: Boolean = false): Store = store ?: Store(demo = demo).also { store = it }
}

/** Where a phone is: the servers list, or one server's page. (A wide window uses Store.chosenServer.) */
class Nav { var server by mutableStateOf<String?>(null) }

val LocalStore = staticCompositionLocalOf<Store> { error("no store") }
val LocalNav = staticCompositionLocalOf<Nav> { error("no nav") }

@Composable
fun App(store: Store, dark: Boolean = isSystemInDarkTheme(), sheets: Sheets = remember { Sheets() }) {
    VPNSyncTheme(dark) {
        val nav = remember { Nav() }
        // (the theme's background and text colours for everything under it: without a Surface, text is black in dark mode)
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            val locked = store.locked
            CompositionLocalProvider(LocalStore provides store, LocalNav provides nav, LocalCovered provides locked) {
                // Under the lock everything stays as it was (a form keeps what was typed), but none of it is there for a
                // screen reader, and a keyboard's Tab doesn't go into it: the lock only covers what the eye sees.
                Box(if (locked) Modifier.fillMaxSize().clearAndSetSemantics { }.focusProperties { onEnter = { cancelFocusChange() } }.focusGroup() else Modifier.fillMaxSize()) {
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
                    when {
                        store.servers.isEmpty() -> WelcomeScreen(store)
                        LocalWide.current -> ServersSplit(store)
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
        ServersList(store, selected = null, onOpen = { nav.server = it })
    }
}

/** A wide window: the servers in a sidebar beside the chosen server, as on the iPad. */
@Composable
private fun ServersSplit(store: Store) {
    val chosen = store.chosenServer
    val live = chosen?.let { store.live[it] }
    Row(Modifier.fillMaxSize()) {
        Box(Modifier.width(360.dp).fillMaxHeight()) { ServersList(store, selected = chosen, onOpen = { store.chosenServer = it }) }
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
