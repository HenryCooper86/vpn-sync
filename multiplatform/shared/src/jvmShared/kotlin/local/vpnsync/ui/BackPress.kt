package local.vpnsync.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.navigationevent.NavigationEventInfo
import androidx.navigationevent.compose.NavigationBackHandler
import androidx.navigationevent.compose.rememberNavigationEventState

/** The sheets of the SheetHost around, if any (BackPress reads it without failing outside one). */
internal val LocalSheetsOrNull = staticCompositionLocalOf<Sheets?> { null }
/** True inside a sheet's own content. */
internal val LocalInSheet = staticCompositionLocalOf { false }

/**
 * Android's Back (and the desktop's Esc) runs this while it's shown. While a sheet is open over it, Back belongs to
 * the sheet, so this stands aside: (a page's handler is made later than the sheets' own, and the newest one would
 * otherwise win, going back under the sheet where it can't be seen).
 */
@Composable
fun BackPress(enabled: Boolean = true, onBack: () -> Unit) {
    val sheets = LocalSheetsOrNull.current
    val covered = sheets != null && sheets.open && !LocalInSheet.current
    RawBackPress(enabled && !covered, onBack)
}

/** The handler itself, for the SheetHost's own (closing the top sheet). */
@Composable
internal fun RawBackPress(enabled: Boolean, onBack: () -> Unit) {
    NavigationBackHandler(rememberNavigationEventState(NavigationEventInfo.None), isBackEnabled = enabled, onBackCompleted = onBack)
}
