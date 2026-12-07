package local.vpnsync.desktop

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.draganddrop.dragAndDropTarget
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draganddrop.DragAndDropEvent
import androidx.compose.ui.draganddrop.DragAndDropTarget
import androidx.compose.ui.draganddrop.awtTransferable
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.application
import androidx.compose.ui.window.rememberWindowState
import java.awt.Dimension
import java.awt.datatransfer.DataFlavor
import java.io.File
import javax.swing.UIManager
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.platform.DesktopPlatform
import local.vpnsync.platform.PickedFile
import local.vpnsync.platform.Platforms
import local.vpnsync.ui.App
import local.vpnsync.ui.AppStore
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.platform.LocalWindowInfo

@OptIn(ExperimentalFoundationApi::class)
fun main(args: Array<String>) {
    val demo = "--demo" in args
    val platform = if (demo) demoPlatform() else DesktopPlatform()
    Platforms.current = platform
    Strings.systemIsChinese = platform.systemIsChinese
    local.vpnsync.platform.AppInfo.version = System.getProperty("vpnsync.version").orEmpty()
    local.vpnsync.ui.settings.LocalImport.scan = { local.vpnsync.platform.LocalVpnSync.scan().map { local.vpnsync.ui.settings.LocalServerRow(it.name, it.server, it.problem) } }
    runBlocking { Strings.load() }
    // Windows' file choosers (folders) look like the system's; Linux keeps Swing's own, without GTK's quirks
    if (platform.os == "windows") runCatching { UIManager.setLookAndFeel(UIManager.getSystemLookAndFeelClassName()) }

    // --demo: the made-up demo servers, no network (pictures, tests)
    val store = AppStore.get(demo = demo)

    application {
        val state = rememberWindowState(size = DpSize(1100.dp, 760.dp))
        Window(onCloseRequest = { store.end(); exitApplication() }, state = state, title = "VPN Sync", icon = rememberVectorPainter(AppIcon.image)) {
            DisposableEffect(window) {
                // (AWT sizes are in the same scaled units as dp)
                window.minimumSize = Dimension(760, 560)
                platform.window = window
                onDispose { platform.window = null }
            }
            // the window coming to the front after a while elsewhere: maybe another network (a laptop moved)
            LaunchedEffect(Unit) { store.becameActive() }
            val focused = LocalWindowInfo.current.isWindowFocused
            LaunchedEffect(focused) { if (focused) store.networkChanged() }
            val drop = remember { FileDrop() }
            Box(Modifier.fillMaxSize().dragAndDropTarget(shouldStartDragAndDrop = { it.hasFiles() }, target = drop)) { App(store) }
        }
    }
}

/** The demo's platform: settings in a folder of its own that goes when the app quits, and no keyring at all. */
private fun demoPlatform(): DesktopPlatform {
    val tmp = java.nio.file.Files.createTempDirectory("vpn-sync-demo").toFile().apply { deleteOnExit() }
    Runtime.getRuntime().addShutdownHook(Thread { tmp.deleteRecursively() })
    val env = mapOf("APPDATA" to "$tmp", "LOCALAPPDATA" to "$tmp", "XDG_DATA_HOME" to "$tmp/data", "XDG_CACHE_HOME" to "$tmp/cache")
    return DesktopPlatform(env = env, home = tmp, keyring = { null })
}

/** A file dropped on the window goes to the app as if it were opened (the first one, when there are several). */
private class FileDrop : DragAndDropTarget {
    override fun onDrop(event: DragAndDropEvent): Boolean {
        val f = event.files()?.firstOrNull { it.isFile && it.length() <= DesktopPlatform.MAX_PICK } ?: return false
        Thread {
            runCatching { f.readBytes() }.getOrNull()?.let { Platforms.incoming.value = PickedFile(f.name, it) }
        }.apply { isDaemon = true }.start()
        return true
    }
}

/** (Only the kind of data while dragging: Windows gives the data itself only on the drop.) */
@OptIn(ExperimentalComposeUiApi::class)
private fun DragAndDropEvent.hasFiles(): Boolean = awtTransferable.isDataFlavorSupported(DataFlavor.javaFileListFlavor)

@OptIn(ExperimentalComposeUiApi::class)
private fun DragAndDropEvent.files(): List<File>? {
    val t = awtTransferable
    if (!t.isDataFlavorSupported(DataFlavor.javaFileListFlavor)) return null
    return (runCatching { t.getTransferData(DataFlavor.javaFileListFlavor) }.getOrNull() as? List<*>)?.filterIsInstance<File>()
}
