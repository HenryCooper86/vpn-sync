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
import local.vpnsync.App
import local.vpnsync.Strings
import local.vpnsync.platform.DesktopPlatform
import local.vpnsync.platform.PickedFile
import local.vpnsync.platform.Platforms

@OptIn(ExperimentalFoundationApi::class)
fun main() {
    val platform = DesktopPlatform()
    Platforms.current = platform
    Strings.systemIsChinese = platform.systemIsChinese
    runBlocking { Strings.load() }
    // Windows' file choosers (folders) look like the system's; Linux keeps Swing's own, without GTK's quirks
    if (platform.os == "windows") runCatching { UIManager.setLookAndFeel(UIManager.getSystemLookAndFeelClassName()) }

    application {
        val state = rememberWindowState(size = DpSize(1100.dp, 760.dp))
        Window(onCloseRequest = ::exitApplication, state = state, title = "VPN Sync", icon = rememberVectorPainter(AppIcon.image)) {
            DisposableEffect(window) {
                // (AWT sizes are in the same scaled units as dp)
                window.minimumSize = Dimension(760, 560)
                platform.window = window
                onDispose { platform.window = null }
            }
            val drop = remember { FileDrop() }
            Box(Modifier.fillMaxSize().dragAndDropTarget(shouldStartDragAndDrop = { it.hasFiles() }, target = drop)) { App() }
        }
    }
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
