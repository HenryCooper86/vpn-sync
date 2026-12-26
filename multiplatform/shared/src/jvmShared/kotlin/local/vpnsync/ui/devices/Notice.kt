// What the owner tells everyone on their devices' pages (vpn-sub notice, contact): a message, for how long, and where
// to ask. From the server's menu, while its subscriptions are on: the pages are served with them
// (ios/VPNSyncPhone/Views/NoticeSheet.swift, app/Subscriptions.swift's NoticeSheet).
package local.vpnsync.ui.devices

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import local.vpnsync.model.PageNotice
import local.vpnsync.model.abbreviatedDateTime
import local.vpnsync.model.shellQuoted
import local.vpnsync.model.trimBlanks
import local.vpnsync.model.trimSpaces
import local.vpnsync.store.Store
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.SheetAction
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.palette

internal fun openNotice(sheets: Sheets, store: Store, server: String, m: NoticeModel = NoticeModel(sheets, store, server)) {
    m.me = sheets.open(
        tr("Message on %@'s Pages", server), tr("Cancel"),
        SheetAction(tr("Save"), enabled = { m.canSave }) { m.save(m.clean, m.contactAddress) },
    ) { NoticeForm(m) }
}

internal class NoticeModel(val sheets: Sheets, val store: Store, val server: String) {
    var me: Sheet? = null
    /** What the server has; null until it says. */
    var was by mutableStateOf<PageNotice?>(null)
    var text by mutableStateOf("")
    var days by mutableStateOf(0)
    var contact by mutableStateOf("")
    var working by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    val clean: String get() = text.trimSpaces()
    val noContact: Boolean get() = contact.trimBlanks().isEmpty()
    /** As the server gets it; null: it isn't an address. */
    val contactAddress: String? get() = if (noContact) "" else PageNotice.contact(contact)
    val tooLong: Boolean get() = clean.length > PageNotice.longest
    val canSave: Boolean get() = !working && was != null && contactAddress != null && !tooLong

    suspend fun load() {
        if (was != null) return          // (what's being typed stays)
        try {
            val n = PageNotice.parse(store.newTool(server, "vpn-sub", "notice", timeout = 30))
            text = n.text; contact = n.contact; was = n; error = null
        } catch (e: CancellationException) { throw e } catch (e: Exception) { error = said(e) }
    }

    /** Only what changed: a message saved again would count as new, from today. [contact] null: it stays. */
    fun save(text: String, contact: String?) {
        val was = was ?: return
        if (working) return
        working = true; error = null
        store.launchChange {
            try {
                if (text != was.text || (days > 0 && text.isNotEmpty())) {
                    if (text.isEmpty()) store.newTool(server, "vpn-sub", "notice", "clear", timeout = 90)
                    // (the text goes in as input: a command line can be read by others on the server)
                    else store.newTool(server, "vpn-sub", "notice", "set" + (if (days > 0) " --days $days" else ""), timeout = 90, stdin = text.toByteArray())
                    this.was = this.was?.copy(text = text); days = 0
                }
                if (contact != null && contact != was.contact) {
                    store.newTool(server, "vpn-sub", "contact", if (contact.isEmpty()) "clear" else shellQuoted(contact), timeout = 90)
                }
                sheets.close(me)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = said(e)
            } finally { working = false }
        }
    }
}

@Composable
private fun NoticeForm(m: NoticeModel) {
    LaunchedEffect(Unit) { m.load() }
    val was = m.was
    BusyOverlay(m.working) {
        Column {
            if (was != null) {
                FormSection(
                    footer = if (m.tooLong) tr("Up to %lld characters; this is %lld.", PageNotice.longest, m.clean.length) else PageNotice.about,
                    footerColor = if (m.tooLong) palette.danger else null,
                ) {
                    row {
                        RowTextField(
                            m.text, { m.text = it }, tr("Message"), RowPadding.fillMaxWidth().heightIn(min = 88.dp),
                            enabled = !m.working, singleLine = false, description = tr("Message"), sentences = true,
                        )
                    }
                }
                FormSection(footer = was.until?.let { tr("(now until %@)", abbreviatedDateTime(it)) }) {
                    row {
                        MenuPicker(
                            tr("Show it"),
                            listOf(0 to tr("until I remove it"), 1 to tr("for a day"), 3 to tr("for 3 days"), 7 to tr("for a week"), 30 to tr("for 30 days")),
                            m.days,
                        ) { m.days = it }
                    }
                }
                val ok = m.contactAddress != null
                FormSection(
                    header = tr("Where they can ask you"),
                    footer = if (ok) tr("A link at the foot of every page. Leave it empty for none.") else tr("A web address (https://) or a mail address."),
                    footerColor = if (ok) null else palette.danger,
                ) {
                    row {
                        RowTextField(
                            m.contact, { m.contact = it }, tr("https://t.me/you or you@example.com"), RowPadding.fillMaxWidth(),
                            keyboard = androidx.compose.ui.text.input.KeyboardType.Uri, enabled = !m.working, description = tr("Contact"),
                        )
                    }
                }
                if (was.text.isNotEmpty()) FormSection {
                    row { ActionRow(tr("Remove Message"), destructive = true, enabled = !m.working) { m.save("", null) } }
                }
            } else if (m.error == null) {
                FormSection { row { ProgressRow(tr("Reading…")) } }
            }
            if (m.working) FormSection { row { ProgressRow(tr("Saving the message…")) } }
            FormError(m.error)
        }
    }
}
