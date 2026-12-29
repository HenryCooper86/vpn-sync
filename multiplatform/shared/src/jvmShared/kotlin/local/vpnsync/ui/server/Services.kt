package local.vpnsync.ui.server

// A service with a panel (Pocket ID, AdGuard Home, Netdata), from a server's page (ServiceViews.swift): its address,
// what signs in to it and the server's note about it (vpn-addon info). Installing and removing add-ons is for the Mac.

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import local.vpnsync.model.AddonInfo
import local.vpnsync.model.ServiceInfo
import local.vpnsync.store.Store
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.ActionRow
import local.vpnsync.ui.devices.FormError
import local.vpnsync.ui.devices.FormSection
import local.vpnsync.ui.devices.NoteRow
import local.vpnsync.ui.devices.ProgressRow
import local.vpnsync.ui.devices.RowPadding
import local.vpnsync.ui.devices.canShareText
import local.vpnsync.ui.devices.copySecret
import local.vpnsync.ui.devices.shareText

internal fun openService(sheets: Sheets, store: Store, server: String, service: AddonInfo) {
    sheets.show(service.name) { ServiceContent(store, server, service.id) }
}

/** The sign-in link and the password are secrets: asked for each time the sheet opens, and kept only while it is open. */
@Composable
private fun ServiceContent(store: Store, server: String, id: String) {
    var info by remember { mutableStateOf<ServiceInfo?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(server, id) {
        try {
            info = ServiceInfo.parse(store.newTool(server, "vpn-addon", "info", id, timeout = 60))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = said(e)
        }
    }
    // (a TV has nothing to open a link with: the address is read off it, and the rest is done on a phone or computer)
    val tv = store.platform.tv
    Column(Modifier.fillMaxWidth()) {
        val i = info
        if (i == null) {
            if (error == null) ProgressRow(tr("Getting the address…"))
            FormError(error)
            return@Column
        }
        i.note?.let { n -> FormSection { row { NoteRow(n) } } }
        i.panel?.let { address ->
            FormSection(header = tr("Panel")) {
                row { Text(address, fontSize = 15.sp, modifier = Modifier.fillMaxWidth().then(RowPadding)) }
                if (!tv) {
                    row { ActionRow(tr("Open Panel"), "external-link") { store.platform.openUrl(address) } }
                    row { ActionRow(tr("Copy Address"), "doc.on.doc") { store.platform.copy(address); store.show(tr("Copied")) } }
                    if (store.canShareText) row { ActionRow(tr("Share…"), "square.and.arrow.up") { store.shareText(address) } }
                }
            }
        }
        i.signIn?.let { link ->
            FormSection(header = tr("Sign-in link"), footer = if (tv) null else tr("Whoever opens it is signed in as the admin. Don't pass it on.")) {
                if (tv) row { NoteRow(tr("Open the sign-in link from a phone or computer: VPN Sync there shows it.")) }
                else {
                    row { ActionRow(tr("Open Sign-In Link"), "external-link") { store.platform.openUrl(link) } }
                    row { ActionRow(tr("Copy Link"), "doc.on.doc") { store.copySecret(link, tr("Copied")) } }
                    if (store.canShareText) row { ActionRow(tr("Share…"), "square.and.arrow.up") { store.shareText(link) } }
                }
            }
        }
        // (nor a login on a TV's screen: it shows the address only)
        if (!tv && (i.user != null || i.password != null)) {
            FormSection(header = tr("Login")) {
                i.user?.let { u -> row { LoginRow(tr("User name"), u) } }
                i.password?.let { p ->
                    row { LoginRow(tr("Password"), p) }
                    row { ActionRow(tr("Copy the password"), "doc.on.doc") { store.copySecret(p, tr("Copied")) } }
                }
            }
        }
    }
}

@Composable
private fun LoginRow(label: String, value: String) {
    Column(Modifier.fillMaxWidth().then(RowPadding), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(label, fontSize = 13.sp)
        Text(value, fontSize = 15.sp)
    }
}
