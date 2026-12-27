// What the screens of this package share: running work on the store's scope, copying and sharing secrets,
// opening and closing sheets one knows again, and the time zone argument the server tools take.
package local.vpnsync.ui.devices

import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.runtime.Composable
import java.time.ZoneId
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import local.vpnsync.model.ProfileFile
import local.vpnsync.store.Store
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.SheetAction
import local.vpnsync.ui.Sheets

/** " --tz Area/City" for vpn-usage, so days follow this device; empty when its zone's name is odd. */
internal fun timeZoneArg(): String {
    val tz = ZoneId.systemDefault().id
    return if (Regex("^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$").matches(tz)) " --tz $tz" else ""
}

internal fun timeZoneName(): String = ZoneId.systemDefault().id

/**
 * Runs [block] on the store's scope (the main thread; the work itself moves to the IO thread inside the store): for reading.
 * What changes a server goes through [Store.launchChange], which leaving the app doesn't cut off.
 */
internal fun Store.launchWork(block: suspend () -> Unit): Job = scope.launch {
    try { block() } catch (e: CancellationException) { throw e } catch (e: Exception) { show(said(e)) }
}

/** Opens a sheet and gives back its handle, so it can be closed later even when others are above it. */
internal fun Sheets.open(
    title: String, dismissLabel: String = tr("Done"), action: SheetAction? = null, scrolls: Boolean = false,
    onClose: (() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
): Sheet {
    show(title, dismissLabel, action, scrolls, onClose = onClose, content = content)
    return stack.last()
}

/** Whether [sheet] is the one on top. */
internal fun Sheets.isTop(sheet: Sheet?): Boolean = sheet != null && stack.lastOrNull() === sheet

/** A link or key: copied marked as sensitive, with a toast. */
internal fun Store.copySecret(text: String, message: String) {
    platform.copy(text, sensitive = true)
    show(message)
}

/** Android has a share sheet for text; a computer copies instead (the copy button is there already), and a TV shows a QR code. */
internal val Store.canShareText: Boolean get() = platform.os == "android" && !platform.tv

internal fun Store.shareText(text: String) {
    launchWork { platform.share(emptyList(), text) }
}

/** A profile file: shared on Android, saved where the user says on a computer. */
internal fun Store.shareFile(f: ProfileFile) {
    launchWork {
        if (platform.os == "android") platform.share(listOf(f.url))
        else if (platform.saveAs(f.name, f.url.readBytes())) show(tr("Saved %@", f.name))
    }
}

/** What a profile file holds; a link without the line break around it. Read when asked for, as the files hold keys. */
internal fun profileText(f: ProfileFile): String? = try {
    val t = f.url.readText()
    if (f.url.extension == "txt") t.trim() else t
} catch (_: Exception) { null }
