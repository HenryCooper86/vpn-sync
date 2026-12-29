// A server's upkeep card, its second SSH port, what to do on a network that cuts a VPN, and the Networks sheet
// (UpkeepViews.swift).
package local.vpnsync.ui.server

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import local.vpnsync.model.NetworkHistory
import local.vpnsync.model.SSHPort
import local.vpnsync.model.ServerUpkeep
import local.vpnsync.model.clauseSep
import local.vpnsync.model.portLabel
import local.vpnsync.model.reportSpan
import local.vpnsync.model.sentences
import local.vpnsync.model.ServerTools
import local.vpnsync.store.ServerExtras
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.SheetAction
import local.vpnsync.ui.palette
import local.vpnsync.ui.relative

/** Restart needed, security updates with a button that installs them now, newer Xray and sing-box. */
@Composable
internal fun UpkeepCard(store: Store, server: String, live: ServerLive, extras: ServerExtras, busy: MutableState<String?>, onRestart: () -> Unit) {
    // the newer of the live stream's numbers and the card's own reading (right after Install, the reading's)
    val u = ServerUpkeep.newest(live.upkeep, live.upkeepTime, extras.upkeep, extras.upkeepTime) ?: return
    val sheets = LocalSheets.current
    val scope = rememberStore()
    val p = palette
    val enabled = busy.value == null

    fun run(text: String, work: suspend () -> String) {
        busy.value = text
        store.launchChange {
            try { store.show(work()) } finally { busy.value = null }
        }
    }

    InfoCard {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            CardTitle(
                "wrench.and.screwdriver", u.summary ?: tr("Nothing to update"),
                tint = if (u.urgent > 0) p.danger else if (u.wantsAttention) p.warning else MaterialTheme.colorScheme.onSurface, modifier = Modifier.weight(1f),
            )
            if (extras.checking) Spinner()
            else TextButton({ scope.launch { extras.loadUpkeep(server, store, check = true) } }, contentPadding = PaddingValues(8.dp), modifier = Modifier.size(32.dp).offset(x = 7.dp)) {      // (icon at the card's edge)
                LucideIcon("arrow.clockwise", size = 18.dp, label = tr("Look for newer versions"), tint = MaterialTheme.colorScheme.primary)
            }
        }
        val installed = u.programs.filter { it.installed != null }
        for (prog in installed) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                    Text(prog.name, fontSize = 15.sp)
                    Text(versions(prog), fontSize = 12.sp, color = secondaryColor)
                    if (prog.urgent) Text(tr("Fixes a security hole: update it now."), fontSize = 12.sp, color = p.danger)
                }
                if (prog.newer) SmallButton(tr("Update…"), enabled = enabled) {
                    sheets.confirm(
                        tr("Update %@?", prog.name),
                        if (prog.id == "pocketid") tr("Its data is copied first. Signing in is off for a moment; if the new version doesn't start, the old one and that copy are put back.")
                        else tr("It's tried with every configuration first, and put back if anything fails. Devices on it reconnect on their own."),
                        confirm = tr("Update"), destructive = false,
                    ) { run(tr("Updating %@…", prog.name)) { extras.update(prog.id, server, store) } }
                }
            }
        }
        if (installed.count { it.newer } > 1) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(tr("Or all of them, one after the other."), fontSize = 13.sp, color = secondaryColor, modifier = Modifier.weight(1f))
                SmallButton(tr("Update All…"), enabled = enabled) {
                    var said = tr("Each new version is tested with the server's settings first. Then devices on it drop for a few seconds and reconnect on their own; one that doesn't start is put back.")
                    if (installed.any { it.id == "pocketid" && it.newer }) said = sentences(said, tr("Signing in with Pocket ID is off for a moment."))
                    sheets.confirm(
                        tr("Update everything on %@?", server),
                        said,
                        confirm = tr("Update All"), destructive = false,
                    ) { run(tr("Updating everything…")) { extras.updateAll(server, store) } }
                }
            }
        }
        u.toolsText?.let { t ->
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(t, fontSize = 13.sp, color = secondaryColor, modifier = Modifier.weight(1f))
                if (u.toolsState == ServerTools.State.older) SmallButton(tr("Update Tools…"), enabled = enabled) { openSetUp(sheets, store, server, toolsOnly = true) }
            }
        }
        if (u.reboot) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(tr("An update needs a restart to take effect."), fontSize = 13.sp, color = secondaryColor, modifier = Modifier.weight(1f))
                SmallButton(tr("Reboot…"), enabled = enabled, onClick = onRestart)
            }
        }
        val n = u.security
        if (n != null && n > 0) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(if (n == 1) tr("1 security update waits.") else tr("%lld security updates wait.", n), fontSize = 13.sp, color = secondaryColor, modifier = Modifier.weight(1f))
                SmallButton(tr("Install…"), enabled = enabled) {
                    sheets.confirm(
                        tr("Install the security updates?"),
                        tr("%@ fetches and installs them now. Nothing else is upgraded and the server isn't restarted. Devices may drop for a few seconds. It can take a few minutes.", server),
                        confirm = tr("Install"), destructive = false,
                    ) { run(tr("Installing security updates…")) { extras.installSecurity(server, store) } }
                }
            }
            if (live.addons.none { it.id == "auto-updates" }) {
                Text(tr("The Security updates add-on installs them every day; add it from the Mac."), fontSize = 12.sp, color = secondaryColor)
            }
        }
        val mem = u.memoryText
        if (mem != null && live.addons.none { it.id == "swap" }) {
            Text(sentences(mem, tr("The Swap file add-on adds 1 GB; add it from the Mac.")), fontSize = 12.sp, color = secondaryColor)
        }
        extras.upkeepNote?.let { Text(it, fontSize = 12.sp, color = p.danger) }
        u.uptime?.let { Text(tr("Up for %@", reportSpan(it)), fontSize = 11.sp, color = tertiaryColor) }
    }
}

private fun versions(p: ServerUpkeep.Program): String {
    val a = p.installed
    val b = p.latest
    if (p.newer && a != null && b != null) return tr("%@, newest is %@", a, b)
    return p.installed ?: p.latest ?: ""
}

/** In the Ports card: SSH on a second port, for networks that block the normal one. */
@Composable
internal fun SecondPortRow(store: Store, server: String, extras: ServerExtras, busy: MutableState<String?>) {
    val state = extras.sshPort ?: return
    val sheets = LocalSheets.current
    val port = state.port
    val inUse = port != null && store.portInUse(server) == port

    fun set(p: Int?) {
        busy.value = if (p == null) tr("Turning off the second SSH port…") else tr("Turning on the second SSH port…")
        store.launchChange {
            try { store.show(extras.setSSHPort(p, server, store)) } finally { busy.value = null }
        }
    }

    CardDivider()
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(tr("Second SSH port"), fontSize = 15.sp, fontWeight = FontWeight.Medium)
            Text(
                if (port == null) tr("For networks that block SSH's normal port.")
                else if (inUse) tr("TCP %@. This app is connected over it now.", port.toString())
                else tr("TCP %@. Used when the normal port doesn't get through.", port.toString()),
                fontSize = 12.sp, color = secondaryColor,
            )
        }
        if (port == null) LinkButton(tr("Turn On…"), enabled = busy.value == null) { askPort(sheets, store, server, ::set) }
        else LinkButton(tr("Turn Off…"), enabled = busy.value == null) {
            sheets.confirm(
                tr("Turn off the second SSH port?"),
                if (inUse) tr("This app is connected over it now. If this network blocks the normal port, %@ can't be reached from here any more.", server)
                else tr("SSH answers on its normal port only."),
                confirm = tr("Turn Off"),
            ) { set(null) }
        }
    }
}

/** The sheet that asks for the second port's number. */
private fun askPort(sheets: Sheets, store: Store, server: String, set: (Int) -> Unit) {
    val text = mutableStateOf(SSHPort.usual.toString())
    val valid = { text.value.toIntOrNull()?.takeIf { it in 1024..65535 } }
    sheets.show(tr("SSH on a second port"), dismissLabel = tr("Cancel"), action = SheetAction(tr("Turn On")) {
        val p = valid()
        if (p != null) { sheets.close(); set(p) } else store.show(tr("Use a port from 1024 to 65535."))
    }) {
        Text(tr("A second SSH server on %@, for keys only. This app uses it on networks where the normal port doesn't get through. The normal one isn't touched.", server), fontSize = 14.sp, color = secondaryColor)
        OutlinedTextField(
            text.value, { text.value = it.filter(Char::isDigit).take(5) }, label = { Text(tr("Port")) }, singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number), modifier = Modifier.fillMaxWidth().padding(top = 12.dp),
        )
    }
}

/** This network cuts a VPN: what to use instead. */
@Composable
internal fun NetworkAdviceCard(extras: ServerExtras, onOpen: () -> Unit) {
    val a = extras.advice ?: return
    InfoCard {
        CardTitle("wifi.exclamationmark", tr("On this network"), tint = palette.warning)
        Text(a, fontSize = 13.sp)
        TextButton(onOpen, contentPadding = PaddingValues(0.dp), modifier = Modifier.height(32.dp)) {
            LucideIcon("list.bullet", size = 15.dp, tint = MaterialTheme.colorScheme.primary)
            Spacer(Modifier.width(8.dp))
            Text(tr("Networks"), fontSize = 13.sp)
        }
    }
}

/** What worked on each network in the last 7 days. */
fun openNetworks(sheets: Sheets, store: Store, server: String, extras: ServerExtras) {
    sheets.show(tr("Networks")) { NetworksContent(store, server, extras) }
}

@Composable
private fun NetworksContent(store: Store, server: String, extras: ServerExtras) {
    LaunchedEffect(server) { extras.loadNetworks(server, store) }
    val h = extras.networks
    val note = extras.networksNote
    val p = palette
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        if (h != null) {
            if (h.rows.isEmpty()) Text(tr("No connections in the last 7 days."), color = secondaryColor)
            for (n in h.networks) {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(Modifier.padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(n.name, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = secondaryColor)
                        if (n.name == extras.here) Text(tr("This network"), fontSize = 13.sp, color = MaterialTheme.colorScheme.primary)
                    }
                    Card(radius = 18.dp, padding = 14.dp) {
                        Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            for (r in n.rows) NetworkRow(r)
                            h.advice(n.name)?.let { Text(it, fontSize = 13.sp, color = secondaryColor) }
                        }
                    }
                }
            }
            Text(
                tr("The networks devices connected from in the last 7 days, with all devices counted together. Cut: it went silent within 5 minutes of connecting. Of the add-on VPNs, only AmneziaWG is recorded."),
                fontSize = 12.sp, color = secondaryColor, modifier = Modifier.padding(horizontal = 4.dp),
            )
        } else if (note != null) {
            Text(note, color = secondaryColor)
        } else {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Spinner(); Text(tr("Reading…"), color = secondaryColor)
            }
        }
    }
}

@Composable
private fun NetworkRow(r: NetworkHistory.Row) {
    val p = palette
    val (icon, color) = when (r.verdict) {
        NetworkHistory.Row.Verdict.works -> "checkmark.circle" to p.online
        NetworkHistory.Row.Verdict.cuts -> "xmark.octagon" to p.danger
        NetworkHistory.Row.Verdict.few -> "questionmark.circle" to secondaryColor
    }
    Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.padding(top = 2.dp)) { LucideIcon(icon, size = 18.dp, tint = color) }
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(buildAnnotatedString { bold(portLabel(r.vpn)); append(" "); append(r.text) }, fontSize = 15.sp)
            Text(listOf(tr("%@ online", reportSpan(r.online)), relative(r.last)).joinToString(clauseSep), fontSize = 12.sp, color = secondaryColor)
        }
    }
}
