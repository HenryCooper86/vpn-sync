package local.vpnsync.ui

import androidx.compose.runtime.Composable

/**
 * Inside a Dialog: hides the dialog's window while [hidden], without closing it, so what was typed in it stays.
 *
 * On Android a dialog is a window of its own in front of the app's window, where the lock is drawn: a sheet on a wide
 * screen (a tablet) stayed in front of the lock, readable and usable. A desktop's dialog is drawn in the app's
 * window, and the desktop has no lock: nothing to do there.
 */
@Composable
internal expect fun HideDialogWindow(hidden: Boolean)
