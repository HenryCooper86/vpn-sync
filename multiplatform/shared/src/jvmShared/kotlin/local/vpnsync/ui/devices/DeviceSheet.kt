// A device's sheet: its connections, usage, limit, pause, name and rules, profiles (QR codes, share, save, copy), its
// subscription address and setup link, Replace Keys, Lost Device and Remove (DeviceSheet in DeviceViews.swift).
package local.vpnsync.ui.devices

import kotlinx.coroutines.Job
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import local.vpnsync.ui.Selectable
import androidx.compose.material3.LinearProgressIndicator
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import local.vpnsync.link.KeysChange
import local.vpnsync.link.changingKeys
import local.vpnsync.model.AutoConnect
import local.vpnsync.model.DeviceUsage
import local.vpnsync.model.NotSent
import local.vpnsync.model.ProfileFile
import local.vpnsync.model.Profiles
import local.vpnsync.model.ServerDisguise
import local.vpnsync.model.clauseSep
import local.vpnsync.model.clientPlatformName
import local.vpnsync.model.formatBytes
import local.vpnsync.model.formatRate
import local.vpnsync.model.portLabel
import local.vpnsync.model.prettyClientApp
import local.vpnsync.model.shellQuoted
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.awaitFront
import local.vpnsync.store.followRelayed
import local.vpnsync.store.fetch
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.DeviceAvatar
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.UsageMeter
import local.vpnsync.ui.palette
import local.vpnsync.ui.traffic.DeviceReportSection
import local.vpnsync.ui.traffic.TrendsCard

/** Opens a device's sheet. */
internal fun openDevice(sheets: Sheets, store: Store, server: String, device: String, live: ServerLive): DeviceSheetModel {
    val m = DeviceSheetModel(sheets, store, server, device, live)
    // the profile files hold private keys: they are deleted when the sheet closes, not when its content is composed again
    m.me = sheets.open(live.title(device), onClose = { m.closed() }) { DeviceSheetContent(m) }
    return m
}

internal class DeviceSheetModel(val sheets: Sheets, val store: Store, val server: String, val device: String, val live: ServerLive) {
    var me: Sheet? = null
    var files by mutableStateOf<List<ProfileFile>>(emptyList())
    var loadingFiles by mutableStateOf(false)
    var filesError by mutableStateOf<String?>(null)
    var busy by mutableStateOf(false)
    var rekeying by mutableStateOf(false)
    val sub = DeviceSubscription()
    val setup = DeviceSetupLink()
    private var started = false
    private var closed = false
    private var loading: Job? = null

    /** What's still on its way isn't fetched or written any more. */
    fun closed() {
        closed = true
        loading?.cancel()
        if (store.profilesOf == null || store.profilesOf === this) { Profiles.clear(store.profilesDir); store.profilesOf = null }
    }

    /** Fetches the files, and what [then] does, for as long as the page is open. */
    fun load(then: suspend () -> Unit = {}): Job? = if (closed) null else store.launchWork { loadFiles(); then() }.also { loading = it }

    /** Loads what the sheet shows, once: the profiles, the subscription address and the setup link. */
    fun start() {
        if (started) return
        started = true
        load { loadSubscription() }
    }

    suspend fun loadAll() { started = true; load { loadSubscription() }?.join() }

    private suspend fun loadFiles() {
        store.profilesOf = this
        loadingFiles = true; filesError = null
        try { files = Profiles.fetch(device, server, store) }
        catch (e: CancellationException) { throw e }
        catch (e: Exception) { filesError = said(e) }
        finally {
            loadingFiles = false
            // (a file that was being written as the page closed is there only now)
            if (closed && (store.profilesOf == null || store.profilesOf === this)) { Profiles.clear(store.profilesDir); store.profilesOf = null }
        }
    }

    suspend fun loadSubscription() {
        sub.load(device, server, store)
        if (sub.state?.on == true) setup.load(device, server, store)
    }

    /** Opens Connect Automatically…; null when this device has no WireGuard or is of a kind that can't. */
    fun autoConnect(sheets: Sheets): (() -> Unit)? {
        if (files.none { it.url.extension == "conf" && it.addon == null } || AutoConnect.modes(live.kind(device)).isEmpty()) return null
        return {
            openAutoConnect(sheets, store, server, device, live) {
                if (sub.state?.on == true) store.launchChange { setup.replaced(device, server, store) }
            }
        }
    }

    fun setPaused(on: Boolean) {
        busy = true
        store.launchChange { try { live.setPaused(device, on) } finally { busy = false } }
    }

    fun clearLimit() {
        busy = true
        store.launchChange {
            try {
                store.newTool(server, "vpn-usage", "limit", "${shellQuoted(device)} --clear")
                live.refreshUsage()
                store.show(tr("%@ has no usage limit now.", live.title(device)))
            } catch (e: CancellationException) { throw e } catch (e: Exception) { store.show(said(e)) } finally { busy = false }
        }
    }

    fun rekey() {
        rekeying = true
        store.launchWork {
            try {
                store.changing {
                    // (this device may be the one, and on that VPN)
                    store.changingKeys(server, listOf(device), removes = false) {
                        try {
                            store.newTool(server, "vpn-rekey", shellQuoted(device), timeout = 180)
                            val left = store.followRelayed(server, listOf(device), rekey = true)
                            // (when it's this one, its profile is fetched after this: nothing to give by hand)
                            val said = when {
                                store.thisDevice?.entry(server)?.device != device -> tr("%@ has new keys. Give it its new profile.", live.title(device))
                                store.platform.os == "android" -> tr("%@ has new keys. This phone gets its new profile by itself.", live.title(device))
                                else -> tr("%@ has new keys. This computer gets its new profile by itself.", live.title(device))
                            }
                            store.show(listOfNotNull(said, left).joinToString(" "))
                            KeysChange.Done
                        } catch (e: CancellationException) { throw e } catch (e: Exception) {
                            // (they may have been made all the same: where it comes out of another server is said)
                            val left = if (e is NotSent) null else store.followRelayed(server, listOf(device), rekey = true, made = false)
                            sheets.confirm(tr("The keys weren't replaced"), listOfNotNull(said(e), left).joinToString(" "), tr("OK"), destructive = false) {}
                            if (e is NotSent) KeysChange.NotDone else KeysChange.Unsure
                        }
                    }
                    // what's there now, whichever way it went
                    live.refreshDevices()
                    live.refreshUsage()
                }
                files = emptyList()
                // (the new profiles hold keys: not on this device while the app is away or locked)
                if (!closed) store.awaitFront()
                load { loadSubscription() }?.join()
            } finally { rekeying = false }
        }
    }

    fun remove() {
        busy = true
        store.launchChange {
            try { if (live.remove(listOf(device))) sheets.close(me) } finally { busy = false }
        }
    }
}

/** "iOS, OpenVPN Connect 3.7.4", as far as the OpenVPN client said. */
private fun clientLine(platform: String, app: String): String =
    listOfNotNull(if (platform == "-" || platform.isEmpty()) null else clientPlatformName(platform), prettyClientApp(app)).joinToString(clauseSep)

@Composable
internal fun DeviceSheetContent(m: DeviceSheetModel) {
    val live = m.live
    val store = m.store
    val n = m.device
    val sheets = LocalSheets.current
    LaunchedEffect(Unit) { m.start() }
    // the files are deleted in the background (they hold private keys): back again and unlocked, the ones that went
    // are fetched again, as on the iPhone
    var wasAway by remember { mutableStateOf(false) }
    val ready = !store.inBackground && !store.locked
    LaunchedEffect(ready) {
        if (!ready) { wasAway = true; return@LaunchedEffect }
        if (wasAway && !m.loadingFiles && !m.rekeying && (m.files.isEmpty() || m.files.any { !it.url.exists() })) m.load()
        wasAway = false
    }
    BusyOverlay(m.busy || m.rekeying) {
        Column {
            if (m.busy) LinearProgressIndicator(Modifier.fillMaxWidth().padding(bottom = 4.dp))
            DeviceHeader(live, n)
            ConnectionSection(live, n)
            InUseSection(live, n)
            DataSection(m)
            DeviceRulesSection(store, m.server, n, live)
            DeviceReportSection(store, m.server, live, n)
            ProfilesSection(m)
            SubscriptionSection(store, m.sub, m.server, n)
            SetupLinkSection(store, m.setup, m.sub, m.server, n, live.title(n), onAuto = m.autoConnect(sheets))
            DangerSections(m)
        }
    }
}

@Composable
private fun DeviceHeader(live: ServerLive, n: String) {
    Card(radius = 22.dp, padding = 16.dp) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            DeviceAvatar(live.kind(n), live.isOnline(n), size = 52.dp, name = n)
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                if (live.title(n) != n) Selectable { Text(n, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                Text(live.via(n) ?: tr("Not connected"), fontSize = 15.sp)
                live.devInfo[n]?.let { info -> Text(clientLine(info.platform, info.app), fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                val r = live.rates[n]
                if (live.isOnline(n) && r != null) {
                    Text("↓ ${formatRate(r.down)}   ↑ ${formatRate(r.up)}", fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

/** Each VPN it's connected on: the server port it reaches and its own address and port. */
@Composable
private fun ConnectionSection(live: ServerLive, n: String) {
    val conns = live.connections(n)
    if (conns.isEmpty()) return
    FormSection(
        header = tr("Connection"),
        footer = tr("“From” is the device's own address and port as the server sees it; behind a router or mobile network that's the router's."),
    ) {
        for (c in conns) row {
            Column(RowPadding.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(c.vpn, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
                    androidx.compose.foundation.layout.Spacer(Modifier.weight(1f))
                    c.server?.let { Text(tr("server %@", it), fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                }
                Selectable { Text(tr("From %@", c.from), fontSize = 15.sp) }
                c.vpnIP?.let { Text(tr("VPN address %@", it), fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
        }
    }
}

/** In use from several places at once: how many, and their networks. */
@Composable
private fun InUseSection(live: ServerLive, n: String) {
    val inUse = live.usage?.inUse?.get(n) ?: return
    FormSection {
        row {
            Row(RowPadding.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                LucideIcon("mappin.and.ellipse", size = 20.dp, tint = palette.warning)
                Text(inUse.label, fontSize = 15.sp, color = palette.warning)
            }
        }
        for (network in inUse.networks) row {
            Selectable { Text(network, fontSize = 14.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = RowPadding.fillMaxWidth()) }
        }
    }
}

/** A device's trends, from its sheet. */
private fun openDeviceTrends(sheets: Sheets, live: ServerLive, device: String) {
    sheets.show(live.title(device), id = "trends:$device") { Column { TrendsCard(live, device) } }
}

@Composable
private fun DataSection(m: DeviceSheetModel) {
    val live = m.live
    val store = m.store
    val n = m.device
    val sheets = LocalSheets.current
    val usage = live.usage
    val u = usage?.usage?.get(n) ?: DeviceUsage()
    val limit = usage?.limits?.get(n)
    val pause = usage?.paused?.get(n)
    FormSection(header = tr("Data")) {
        row { ValueRow(tr("Today"), formatBytes(u.today)) }
        row { ValueRow(tr("This month"), formatBytes(u.month)) }
        if (limit != null) row {
            Column(RowPadding.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(limit.summary, fontSize = 15.sp)
                limit.tightest(u)?.let { t ->
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        UsageMeter(t.fraction, width = 120.dp)
                        Text(t.text, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }
        if (pause != null) row {
            Row(RowPadding.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                LucideIcon("pause.circle.fill", size = 20.dp, tint = palette.warning)
                Text(pause.label, fontSize = 15.sp, color = palette.warning)
            }
        }
        row { NavRow("chart.bar.xaxis", tr("Trends"), null) { openDeviceTrends(sheets, live, n) } }
        usage?.expiryNote(n)?.let { last -> row { ValueRow(tr("Internet"), last.text) } }
        if (pause?.reason != "expired") {        // only a later last day brings that one back
            row {
                ActionRow(if (pause == null) tr("Pause Internet") else tr("Resume Internet"), if (pause == null) "pause" else "play") { m.setPaused(pause == null) }
            }
        }
        row {
            ActionRow(if (usage?.expiry?.get(n) == null) tr("Set Last Day…") else tr("Change Last Day…"), "calendar") {
                openLastDay(sheets, store, m.server, UsageTarget.Device(n), live)
            }
        }
        row {
            ActionRow(if (limit == null) tr("Set Usage Limit…") else tr("Edit Usage Limit…"), "gauge.with.dots.needle.50percent") {
                openLimit(sheets, store, m.server, UsageTarget.Device(n), live)
            }
        }
        if (limit != null) row {
            ActionRow(tr("Remove Limit"), "xmark.circle", destructive = true) {
                sheets.confirm(
                    tr("Remove the usage limit for %@?", n),
                    tr("Its data use isn't limited any more. If this limit paused it, it gets internet again."),
                    tr("Remove Limit"),
                ) { m.clearLimit() }
            }
        }
    }
}

/** Whether [f] is one that a TV can be sent: WireGuard's, AmneziaWG's or a link. A server may have only the last two. */
private fun forTv(f: ProfileFile): Boolean = when (f.url.extension) {
    "conf" -> f.addon == null || f.addon == "amneziawg"
    "txt" -> f.addon == null || f.addon == "hysteria2" || f.addon == "shadowsocks"
    else -> false
}

@Composable
private fun ProfilesSection(m: DeviceSheetModel) {
    val store = m.store
    val sheets = LocalSheets.current
    FormSection(
        header = tr("Profiles"),
        footer = if (store.platform.tv) tr("Scan a code with the device that uses it: WireGuard's in the WireGuard app, Reality's in V2Box, Streisand, FoXray or Shadowrocket. OpenVPN has no code: its file comes with the setup link below.")
            else tr("Share a profile to the device that uses it. The WireGuard QR code is for the WireGuard app; the Reality link or QR code is for V2Box, Streisand, FoXray or Shadowrocket."),
    ) {
        if (m.loadingFiles) row { ProgressRow(tr("Getting profiles…")) }
        m.filesError?.let { e -> row { NoteRow(e, palette.danger) } }
        for (f in m.files) row {
            val ext = f.url.extension
            val addon = f.addon
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 4.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                LucideIcon(f.symbol, size = 20.dp, tint = MaterialTheme.colorScheme.primary)
                Column(Modifier.weight(1f).padding(start = 12.dp)) {
                    Text(f.label, fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (f.stronger) Text(if (f.old) tr("Networks have learned to block this one: see Stronger Disguise.") else tr("Needs %@ or later", ServerDisguise.app), fontSize = 12.sp, lineHeight = 16.sp, color = palette.warning)
                }
                // (read when tapped, not on every redraw: the files hold the keys)
                if (ext == "conf") {
                    IconAction("qrcode", if (addon != null) tr("Show %@ QR code", portLabel(addon)) else tr("Show WireGuard QR code")) {
                        profileText(f)?.let { openQR(sheets, m.device, it) }
                    }
                }
                if (ext == "txt") {
                    IconAction("qrcode", if (addon != null) tr("Show %@ QR code", portLabel(addon)) else tr("Show Reality QR code")) {
                        profileText(f)?.let { openQR(sheets, m.device, it) }
                    }
                    IconAction("doc.on.doc", if (addon != null) tr("Copy %@ link", portLabel(addon)) else tr("Copy Reality link")) {
                        val link = profileText(f) ?: return@IconAction
                        store.copySecret(link, if (addon != null) tr("%@ link copied", portLabel(addon)) else tr("Reality link copied"))
                    }
                }
                if (store.platform.os == "android") IconAction("square.and.arrow.up", tr("Share %@", f.name)) { store.shareFile(f) }
                else IconAction("square.and.arrow.down", tr("Save %@", f.name)) { store.shareFile(f) }
            }
        }
        if (!store.platform.tv && m.files.any(::forTv)) row {
            ActionRow(tr("Send to TV…"), "tv") { openSendToTv(sheets, store, m.server, m.device) }
        }
    }
}

@Composable
private fun DangerSections(m: DeviceSheetModel) {
    val live = m.live
    val sheets = LocalSheets.current
    val n = m.device
    FormSection(footer = tr("For a lost device or a profile that got out: new keys on every VPN, with the same name and settings.")) {
        if (m.rekeying) row { ProgressRow(tr("Replacing the keys… this takes up to 3 minutes.")) }
        row {
            ActionRow(tr("Replace Keys…"), "key", destructive = true) {
                sheets.confirm(
                    tr("Replace the keys of %@?", live.title(n)),
                    listOfNotNull(
                        tr("Its profiles, links, subscription address and setup link stop working at once, on every VPN. The device has no VPN until it gets its new profile. Its usage, limits and settings stay. This can't be undone."),
                        m.store.thisDevice?.blockLifts(m.store, m.server, listOf(n)),
                    ).joinToString("\n\n"),
                    tr("Replace Keys"),
                ) { m.rekey() }
            }
        }
        row { ActionRow(tr("Lost Device — Revoke & Re-issue…"), "exclamationmark.shield", destructive = true) { openLostDevice(sheets, m.store, m.server, n, live) } }
    }
    FormSection(footer = tr("Revokes its OpenVPN certificate, removes its WireGuard peer on %@. This can't be undone.", m.server)) {
        row {
            ActionRow(tr("Remove Device…"), destructive = true) {
                val note = m.store.thisDevice?.blockStays(m.store, m.server, listOf(n))
                sheets.confirm(tr("Remove %@?", n), listOfNotNull(tr("Its profiles stop working on every VPN."), note).joinToString("\n\n"), tr("Remove %@", n)) { m.remove() }
            }
        }
    }
}
