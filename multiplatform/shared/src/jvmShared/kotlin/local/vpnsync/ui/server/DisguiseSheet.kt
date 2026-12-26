// Stronger Disguise, from the Server care card (app/DisguiseSheet.swift): which of AmneziaWG's two disguises each device
// uses. They run side by side on the server; a device that changes to the stronger one needs a new profile, and works
// with its old one until then. What it does is in store/ServerCare.kt.
package local.vpnsync.ui.server

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import local.vpnsync.model.ServerDisguise
import local.vpnsync.store.ServerCare
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.launchCareWork
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LocalSheet
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LocalWide
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Menu
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.ProgressRow
import local.vpnsync.ui.devices.RowPadding
import local.vpnsync.ui.devices.openSendProfile
import local.vpnsync.ui.icon
import local.vpnsync.ui.mainButtonColors
import local.vpnsync.ui.palette

internal fun openDisguise(sheets: Sheets, store: Store, server: String, care: ServerCare, live: ServerLive) {
    care.forgetSaid()
    sheets.show(tr("Stronger Disguise")) { DisguiseContent(store, server, care, live) }
}

@Composable
internal fun DisguiseContent(store: Store, server: String, care: ServerCare, live: ServerLive) {
    val wide = LocalWide.current
    // a phone has its own large heading, so its bar names the server
    val sheet = LocalSheet.current
    val bar = if (wide) tr("Stronger Disguise") else server
    LaunchedEffect(bar) { sheet?.title = bar }
    // (who has connected, as it happens)
    LaunchedEffect(Unit) {
        while (true) {
            if (!store.inBackground && !store.locked) care.loadDisguise(server, store)
            delay(15_000)
        }
    }
    Column(Modifier.fillMaxWidth().padding(top = 2.dp), verticalArrangement = Arrangement.spacedBy(if (wide) 12.dp else 14.dp)) {
        val where = tr("AmneziaWG on %@", server)
        if (wide) {
            Text(where, fontSize = 14.sp, color = secondaryColor, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
        } else {
            Column(Modifier.padding(horizontal = 4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(tr("Disguise"), fontSize = 30.sp, lineHeight = 34.sp, fontWeight = FontWeight.Bold)
                Text(where, fontSize = 15.sp, color = secondaryColor)
            }
        }
        val d = care.disguise
        if (d == null) Asking(store, server, care) else Devices(store, server, care, live, d, wide)
    }
}

@Composable
private fun Asking(store: Store, server: String, care: ServerCare) {
    val sheets = LocalSheets.current
    val note = care.disguiseNote
    Card(padding = 0.dp) {
        if (note == null) ProgressRow(tr("Asking %@…", server))
        else Column(RowPadding.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            val quiet = care.disguiseNeedsTools || care.disguiseMissing
            Text(note, fontSize = 14.sp, lineHeight = 19.sp, textAlign = TextAlign.Center, color = if (quiet) MaterialTheme.colorScheme.onSurface else palette.danger)
            if (care.disguiseMissing) Text(tr("Add it in VPN Sync on the Mac."), fontSize = 13.sp, lineHeight = 17.sp, textAlign = TextAlign.Center, color = secondaryColor)
            if (care.disguiseNeedsTools) SmallButton(tr("Set Up…")) { sheets.close(); openSetUp(sheets, store, server, toolsOnly = true) }
            else SmallButton(tr("Try Again")) { store.launchCareWork { care.loadDisguise(server, store) } }
        }
    }
}

@Composable
private fun Devices(store: Store, server: String, care: ServerCare, live: ServerLive, d: ServerDisguise, wide: Boolean) {
    val radius = if (wide) 16.dp else 20.dp
    if (d.renewable) Renew(store, server, care, radius)
    Card(radius = radius, padding = 0.dp) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = if (wide) 17.dp else 15.dp, vertical = 15.dp).semantics(mergeDescendants = true) {},
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(if (wide) 15.dp else 13.dp),
        ) {
            Box(Modifier.size(50.dp).clip(CircleShape).background(palette.track), contentAlignment = Alignment.Center) {
                LucideIcon("eye-off", size = 26.dp, tint = palette.accentInk)
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(tr("%lld of %lld devices use the stronger one", d.stronger, d.devices.size), fontSize = if (wide) 17.sp else 16.sp, lineHeight = 22.sp, fontWeight = FontWeight.Bold)
                Text(tr("Harder for a network to recognise and block."), fontSize = 14.sp, lineHeight = 18.sp, color = secondaryColor)
            }
        }
    }
    // many devices scroll by themselves in a wide window, so that what's below stays in sight (as the Mac's sheet)
    if (d.devices.isNotEmpty()) Card(radius = radius, padding = 0.dp) {
        Column(if (wide && d.devices.size > 6) Modifier.heightIn(max = 340.dp).verticalScroll(rememberScrollState()) else Modifier) {
            for ((i, device) in d.devices.withIndex()) {
                if (i > 0) HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
                DeviceLine(store, server, care, live, device, wide)
            }
        }
    }
    care.disguiseFailed?.let { Text(it, fontSize = 13.sp, lineHeight = 17.sp, color = palette.danger, modifier = Modifier.padding(horizontal = 6.dp)) }
    care.disguiseSaid?.let { Text(it, fontSize = 13.sp, lineHeight = 17.sp, color = secondaryColor, modifier = Modifier.padding(horizontal = 6.dp)) }
    val needs = tr("The stronger one needs %@ or later on the device, and a new profile.", ServerDisguise.app)
    val both = tr("Both run side by side, so nobody is cut off.")
    if (wide) {
        Row(Modifier.padding(horizontal = 6.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            LucideIcon("smartphone", size = 16.dp, tint = secondaryColor, modifier = Modifier.padding(top = 1.dp))
            Text(needs, fontSize = 13.sp, lineHeight = 18.sp, color = secondaryColor)
        }
        Row(Modifier.fillMaxWidth().padding(start = 6.dp, top = 2.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(both, fontSize = 12.sp, color = secondaryColor, modifier = Modifier.weight(1f))
            Send(store, server, care, live, d.pending, wide = true)
        }
    } else {
        Send(store, server, care, live, d.pending, wide = false)
        // (a Chinese full stop has its own space)
        Text(if (both.endsWith("。")) both + needs else "$both $needs", fontSize = 13.sp, lineHeight = 18.sp, color = secondaryColor, modifier = Modifier.padding(horizontal = 6.dp))
    }
}

/** The server still has version 2 of it, which networks have learned to block: what that means, and the way to the new one. */
@Composable
private fun Renew(store: Store, server: String, care: ServerCare, radius: Dp) {
    val sheets = LocalSheets.current
    val orange = palette.warning
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(radius)).background(orange.copy(alpha = 0.14f)).padding(horizontal = 16.dp, vertical = 14.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        LucideIcon("triangle-alert", size = 17.dp, tint = orange, modifier = Modifier.padding(top = 2.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Column(Modifier.semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(tr("A newer disguise is out"), fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold)
                Text(tr("Networks have learned to block the version these devices use. The new one, 3.1, hides more of every packet."), fontSize = 14.sp, lineHeight = 19.sp, color = secondaryColor)
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                SmallButton(tr("Renew the Disguise"), enabled = care.disguiseBusy == null) {
                    sheets.confirm(
                        tr("Renew the disguise on %@?", server), tr("The devices on it need their new profile. Until they have it, their standard one keeps working."),
                        tr("Renew the Disguise"), destructive = false,
                    ) { store.launchChange { care.renewDisguise(server, store) } }
                }
                if (care.disguiseBusy == ServerCare.RENEWING) Spinner()
            }
        }
    }
}

/** A device: what it is, where it has got to, and which of the two it uses. A phone has the choice below. */
@Composable
private fun DeviceLine(store: Store, server: String, care: ServerCare, live: ServerLive, d: ServerDisguise.Device, wide: Boolean) {
    val title = live.title(d.name)
    val who: @Composable (Modifier) -> Unit = { modifier ->
        Row(modifier.semantics(mergeDescendants = true) {}, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.size(34.dp).clip(RoundedCornerShape(10.dp)).background(palette.track), contentAlignment = Alignment.Center) {
                LucideIcon(live.kind(d.name).icon(), size = 18.dp, tint = palette.accentInk)
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                Text(title, fontSize = if (wide) 14.sp else 16.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val orange = if (palette.dark) Color(0xFFFFB66B) else Color(0xFF8A4B00)
                Text(d.say(store.clock()), fontSize = 13.sp, lineHeight = 17.sp, color = if (d.waits) orange else secondaryColor)
            }
        }
    }
    val spinner: @Composable () -> Unit = { if (care.disguiseBusy == d.name) Spinner() }
    if (wide) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            who(Modifier.weight(1f))
            spinner()
            Choice(store, server, care, d, title, height = 28)
        }
    } else {
        Column(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 13.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            who(Modifier.fillMaxWidth())
            Row(Modifier.padding(start = 46.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Choice(store, server, care, d, title, height = 36)
                spinner()
            }
        }
    }
}

/** Standard or Stronger. Picking applies at once; going back from a stronger profile that has connected asks first. */
@Composable
private fun Choice(store: Store, server: String, care: ServerCare, d: ServerDisguise.Device, title: String, height: Int) {
    val sheets = LocalSheets.current
    val idle = care.disguiseBusy == null
    fun change(stronger: Boolean) = store.launchChange { care.changeDisguise(d.name, stronger, server, store) }
    fun pick(stronger: Boolean) {
        if (d.stronger == stronger) return
        if (!stronger && d.seen != null) {
            sheets.confirm(
                tr("Back to the standard one?"), tr("The profile %@ uses now stops working. It needs the standard one again, from its setup link.", title),
                tr("Use the Standard One"), destructive = false,
            ) { change(false) }
        } else change(stronger)
    }
    val label = tr("Disguise of %@", title)
    Row(
        Modifier.alpha(if (idle || care.disguiseBusy == d.name) 1f else 0.5f).clip(CircleShape).background(palette.track).padding(3.dp)
            .selectableGroup().semantics { contentDescription = label },
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        for (stronger in listOf(false, true)) {
            val on = d.stronger == stronger
            // (as the iPhone's: the accent on a light backdrop, white on a dark one)
            val fill = if (palette.dark) palette.chosen else palette.accent
            val ink = if (palette.dark) palette.chosenInk else Color.White
            Box(
                Modifier.height(height.dp).clip(CircleShape).background(if (on) fill else Color.Transparent)
                    .selectable(on, enabled = idle, role = Role.RadioButton) { pick(stronger) }
                    .testTag("disguise-${d.name}-${if (stronger) "stronger" else "standard"}").padding(horizontal = 13.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(if (stronger) tr("Stronger") else tr("Standard"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = if (on) ink else MaterialTheme.colorScheme.onSurface)
            }
        }
    }
}

/** The setup link for the device that waits for its new profile; of several, which one is chosen first. */
@Composable
private fun Send(store: Store, server: String, care: ServerCare, live: ServerLive, who: List<ServerDisguise.Device>, wide: Boolean) {
    if (who.isEmpty()) return
    val sheets = LocalSheets.current
    var menu by remember { mutableStateOf(false) }
    val label = if (who.size == 1) tr("Send New Profile") else tr("Send New Profiles")
    fun send(name: String) = openSendProfile(sheets, store, server, name, live.title(name))
    Box(if (wide) Modifier else Modifier.fillMaxWidth()) {
        Button(
            { if (who.size == 1) send(who[0].name) else menu = true }, enabled = care.disguiseBusy == null, colors = mainButtonColors(),
            modifier = (if (wide) Modifier.heightIn(min = 32.dp) else Modifier.fillMaxWidth().heightIn(min = 48.dp)).testTag("disguise-send"),
        ) {
            LucideIcon("link", size = 15.dp, modifier = Modifier.padding(end = 7.dp))
            Text(label, fontSize = if (wide) 14.sp else 16.sp, fontWeight = FontWeight.SemiBold)
        }
        Menu(menu, { menu = false }) {
            for (d in who) DropdownMenuItem({ Text(live.title(d.name)) }, onClick = { menu = false; send(d.name) })
        }
    }
}
