// Sheets, confirmations and toasts, the same on every screen. Where the iPhone shows a sheet, a phone here shows a
// full-screen page with a top bar (Done/Cancel and the title), and a wide window (tablet, desktop) shows a dialog
// in the middle, 560 dp wide. Screens open them through LocalSheets; SheetHost (once, at the root) shows them.
package local.vpnsync.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CenterAlignedTopAppBar
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Snackbar
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.key
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.delay
import local.vpnsync.tr

/** A sheet: its title, what closes it, and what's in it. */
class Sheet internal constructor(
    title: String,
    dismissLabel: String,
    action: SheetAction?,
    val content: @Composable ColumnScope.() -> Unit,
    /** Whether the sheet scrolls its content itself (lists); otherwise the host scrolls it. */
    val scrolls: Boolean,
    /** Names a kind of sheet that only one of may be open (Settings); null for the rest. */
    val id: String? = null,
    /** What to do when the sheet leaves the stack, by whatever way (see [Sheets.close]); never when only its content is composed again. */
    private val onClose: (() -> Unit)? = null,
) {
    /** Shown in the bar; a sheet may change it (the report's range). */
    var title by mutableStateOf(title)
    /** A trailing action ("Save", "Add"), when the sheet has one; null hides it. A sheet may bring it with a change. */
    var action by mutableStateOf(action)
    /** The leading button: "Done" by default; a sheet that changes things says "Cancel" (until it has done it). */
    var dismissLabel by mutableStateOf(dismissLabel)

    private var closed = false

    /** Runs [onClose], once. */
    internal fun closedNow() {
        if (closed) return
        closed = true
        onClose?.invoke()
    }
}

/** The sheet this content is in (null outside one). */
val LocalSheet = staticCompositionLocalOf<Sheet?> { null }

class SheetAction(val label: String, val enabled: () -> Boolean = { true }, val run: () -> Unit)

/** A question before something that can't be undone ("Remove pixel-8?"). */
class Confirmation(val title: String, val message: String?, val confirm: String, val destructive: Boolean, val run: () -> Unit)

/** What screens use to show sheets, ask and tell. Provided by [SheetHost]. */
class Sheets {
    internal val stack = mutableStateListOf<Sheet>()
    internal var asking by mutableStateOf<Confirmation?>(null)
    internal var toast by mutableStateOf<String?>(null)
    /** The open menu, where there's no pointer ([LocalRemote]). */
    internal var menu by mutableStateOf<RemoteMenu?>(null)

    /** Opens a sheet on top of whatever is showing. */
    fun show(
        title: String,
        dismissLabel: String = tr("Done"),
        action: SheetAction? = null,
        scrolls: Boolean = false,
        id: String? = null,
        onClose: (() -> Unit)? = null,
        content: @Composable ColumnScope.() -> Unit,
    ): Sheet = Sheet(title, dismissLabel, action, content, scrolls, id, onClose).also { stack += it }

    /** Closes the top sheet. */
    fun close() { if (stack.isNotEmpty()) stack.removeAt(stack.lastIndex).closedNow() }

    /**
     * Closes [sheet] and what was opened on top of it, if it's still open; nothing else. For work that ends after a
     * while (a login, an import): the person may have closed that sheet meanwhile and opened another.
     */
    fun close(sheet: Sheet?) {
        val i = stack.indexOfFirst { it === sheet }
        if (i >= 0) while (stack.size > i) stack.removeAt(stack.lastIndex).closedNow()
    }
    fun closeAll() { while (stack.isNotEmpty()) stack.removeAt(stack.lastIndex).closedNow() }
    val open: Boolean get() = stack.isNotEmpty()
    /** A sheet, a menu or a question is over the page ([LocalRemote]). */
    internal val covered: Boolean get() = open || menu != null || asking != null

    fun confirm(title: String, message: String? = null, confirm: String, destructive: Boolean = true, run: () -> Unit) {
        asking = Confirmation(title, message, confirm, destructive, run)
    }

    /** A short message at the bottom for a few seconds ("Copied", an error). */
    fun toast(message: String) { toast = message }
}

val LocalSheets = staticCompositionLocalOf<Sheets> { error("no SheetHost") }

/**
 * True while the lock is over the app. What's drawn in the app's own window is behind the lock by itself; a menu, a
 * question or a wide screen's sheet is a window of its own on Android, in front of the lock, so those read this: the
 * menu closes, the question isn't shown meanwhile, and the sheet's window is hidden ([HideDialogWindow]).
 */
val LocalCovered = staticCompositionLocalOf { false }

/** A menu that closes when the app locks (see [LocalCovered]): it would be in front of the lock, and usable. */
@Composable
fun Menu(expanded: Boolean, onDismiss: () -> Unit, modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    val covered = LocalCovered.current
    LaunchedEffect(covered) { if (covered) onDismiss() }
    if (LocalRemote.current) {
        val sheets = LocalSheets.current
        val now by rememberUpdatedState(content)
        val dismiss by rememberUpdatedState(onDismiss)
        if (expanded) DisposableEffect(Unit) {
            val mine = RemoteMenu({ dismiss() }) { now(this) }
            sheets.menu = mine
            onDispose { if (sheets.menu === mine) sheets.menu = null }
        }
        return
    }
    DropdownMenu(expanded && !covered, onDismiss, modifier, content = content)
}

/** Whether the window is wide enough for sidebars and dialogs (tablets, desktops): 840 dp and more. */
val LocalWide = staticCompositionLocalOf { false }

/** The app's root: provides [LocalSheets] and [LocalWide], and shows the sheets, questions and toasts. */
@Composable
fun SheetHost(sheets: Sheets = remember { Sheets() }, content: @Composable () -> Unit) {
    if (LocalRemote.current) return RemoteSheetHost(sheets, content)
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= 840.dp
        // the app going away (the window closed, the activity gone): what the sheets clean up runs now, top one first. A
        // sheet's content being composed again (the window crossing 840 dp) is not that.
        DisposableEffect(sheets) { onDispose { sheets.stack.reversed().forEach { it.closedNow() } } }
        CompositionLocalProvider(LocalSheets provides sheets, LocalSheetsOrNull provides sheets, LocalWide provides wide) {
            content()
            RawBackPress(enabled = sheets.stack.isNotEmpty()) { sheets.close() }
            if (wide) {
                sheets.stack.forEach { s -> SheetDialog(s, sheets, top = s === sheets.stack.last()) }
            } else {
                sheets.stack.forEachIndexed { i, s ->
                    AnimatedVisibility(true, enter = slideInVertically { it / 3 } + fadeIn(), exit = slideOutVertically { it / 3 } + fadeOut()) {
                        Surface(Modifier.fillMaxSize().backdrop(), color = Color.Transparent, contentColor = MaterialTheme.colorScheme.onBackground) { SheetPage(s, sheets) }
                    }
                }
            }
            // (a question asked before the app locked waits for the unlock: see LocalCovered)
            sheets.asking?.takeIf { !LocalCovered.current }?.let { c ->
                AlertDialog(
                    onDismissRequest = { sheets.asking = null },
                    title = { Text(c.title) },
                    text = c.message?.let { m -> { Text(m) } },
                    confirmButton = {
                        TextButton({ sheets.asking = null; c.run() }) {
                            Text(c.confirm, color = if (c.destructive) palette.danger else MaterialTheme.colorScheme.primary, fontWeight = FontWeight.SemiBold)
                        }
                    },
                    dismissButton = { TextButton({ sheets.asking = null }) { Text(tr("Cancel")) } },
                )
            }
            // (over a wide screen's sheets the top one's dialog shows it: they are windows above this one)
            if (!(wide && sheets.open)) ToastView(sheets)
        }
    }
}

/** [SheetHost] on a TV: everything in the one window, and only what's on top has the focus. */
@Composable
private fun RemoteSheetHost(sheets: Sheets, content: @Composable () -> Unit) = Box(Modifier.fillMaxSize()) {
    DisposableEffect(sheets) { onDispose { sheets.stack.reversed().forEach { it.closedNow() } } }
    CompositionLocalProvider(LocalSheets provides sheets, LocalSheetsOrNull provides sheets, LocalWide provides false) {
        val over = sheets.menu != null || sheets.asking != null
        Box(Modifier.fillMaxSize().under(over || sheets.open)) { content() }
        for (s in sheets.stack) key(s) { RemoteSheet(s, active = !over && s === sheets.stack.last()) }
        sheets.menu?.let { RemoteMenuPanel(it) }
        sheets.asking?.let { c -> RemoteQuestion(c, no = { sheets.asking = null }) { sheets.asking = null; c.run() } }
        // (after the pages' own, so it comes before them)
        RawBackPress(over || sheets.open) { if (sheets.asking != null) sheets.asking = null else sheets.menu?.dismiss() ?: sheets.close() }
        ToastView(sheets)
    }
}

/** The toast, if there is one, at the bottom of the box it's in. */
@Composable
private fun ToastView(sheets: Sheets) {
    sheets.toast?.let { t ->
        // long enough to read, as on the iPhone; × closes it sooner. Under the lock it waits
        val covered = LocalCovered.current
        LaunchedEffect(t, covered) { if (covered) return@LaunchedEffect; delay(maxOf(3500L, t.length * 1000L / 18)); if (sheets.toast == t) sheets.toast = null }
        Box(Modifier.fillMaxSize().safeDrawingPadding().padding(16.dp), contentAlignment = Alignment.BottomCenter) {
            // (with a remote it would take the focus: it goes by itself)
            if (LocalRemote.current) Snackbar(Modifier.widthIn(max = 520.dp)) { Text(t) }
            else Snackbar(Modifier.widthIn(max = 520.dp).pointerInput(Unit) { detectTapGestures { } }, dismissAction = {
                IconButton({ sheets.toast = null }) { LucideIcon("x", 16.dp, label = tr("Close")) }
            }) { Text(t) }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SheetBar(s: Sheet, sheets: Sheets) {
    CenterAlignedTopAppBar(
        title = { Text(s.title, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleMedium) },
        navigationIcon = { TextButton({ sheets.close() }) { Text(s.dismissLabel) } },
        actions = {
            s.action?.let { a -> TextButton(a.run, enabled = a.enabled()) { Text(a.label, fontWeight = FontWeight.SemiBold) } }
        },
        colors = TopAppBarDefaults.centerAlignedTopAppBarColors(containerColor = Color.Transparent),
    )
}

@Composable
private fun SheetPage(s: Sheet, sheets: Sheets) = CompositionLocalProvider(LocalInSheet provides true, LocalSheet provides s) {
    Scaffold(topBar = { SheetBar(s, sheets) }, containerColor = Color.Transparent, contentColor = MaterialTheme.colorScheme.onBackground) { pad ->
        val body = Modifier.padding(pad).fillMaxSize().imePadding()
        Column((if (s.scrolls) body else body.verticalScroll(rememberScrollState())).padding(horizontal = 16.dp, vertical = 8.dp)) { s.content(this) }
    }
}

@Composable
private fun SheetDialog(s: Sheet, sheets: Sheets, top: Boolean) = CompositionLocalProvider(LocalInSheet provides true, LocalSheet provides s) {
    Dialog(onDismissRequest = { sheets.close() }, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        HideDialogWindow(LocalCovered.current)          // (under the lock: see LocalCovered; the toast goes with it)
        // The dialog's window is the whole screen, so a tap beside the sheet is a tap on the box, which closes it as the
        // dialog's own outside tap would. The sheet takes its own taps, so they don't reach the box.
        Box(
            Modifier.fillMaxSize().pointerInput(Unit) { detectTapGestures { sheets.close() } },
            contentAlignment = Alignment.Center,
        ) {
            Surface(
                Modifier.widthIn(max = 560.dp).fillMaxWidth(0.9f).heightIn(max = 720.dp).pointerInput(Unit) { detectTapGestures { } },
                shape = RoundedCornerShape(24.dp), color = MaterialTheme.colorScheme.background, shadowElevation = 12.dp,
            ) {
                Column(Modifier.backdrop()) {
                    SheetBar(s, sheets)
                    val body = Modifier.fillMaxWidth().weight(1f, fill = false)
                    Column((if (s.scrolls) body else body.verticalScroll(rememberScrollState())).padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 20.dp)) { s.content(this) }
                }
            }
            if (top) ToastView(sheets)
        }
    }
}
