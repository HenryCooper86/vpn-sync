package local.vpnsync.ui

import android.view.View
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.window.DialogWindowProvider

/** As android.app.Dialog.hide() does it: the window's root view is gone, so it isn't drawn, touched or read out. */
@Composable
internal actual fun HideDialogWindow(hidden: Boolean) {
    val window = (LocalView.current.parent as? DialogWindowProvider)?.window ?: return
    DisposableEffect(window, hidden) {
        window.decorView.visibility = if (hidden) View.GONE else View.VISIBLE
        onDispose { }
    }
}
