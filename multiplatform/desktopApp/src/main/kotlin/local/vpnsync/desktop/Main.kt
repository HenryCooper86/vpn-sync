package local.vpnsync.desktop

import androidx.compose.ui.window.Window
import androidx.compose.ui.window.application
import local.vpnsync.App

fun main() = application {
    Window(onCloseRequest = ::exitApplication, title = "VPN Sync") { App() }
}
