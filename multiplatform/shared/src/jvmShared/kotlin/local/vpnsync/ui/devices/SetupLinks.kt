// A device's subscription address and one-time setup link, the guest pass, one device's links on every server, and
// the lost-device button (SetupLinkViews.swift and the subscription parts of DeviceViews.swift).
package local.vpnsync.ui.devices

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.ZoneId
import kotlinx.coroutines.CancellationException
import local.vpnsync.Strings
import local.vpnsync.model.GuestPass
import local.vpnsync.model.Profiles
import local.vpnsync.model.ServerDay
import local.vpnsync.model.SetupLink
import local.vpnsync.model.StoreError
import local.vpnsync.model.Subscription
import local.vpnsync.model.abbreviatedDateTime
import local.vpnsync.model.localizedStandardCompare
import local.vpnsync.model.reason
import local.vpnsync.model.shellQuoted
import local.vpnsync.model.tooOld
import local.vpnsync.model.toolsTooOld
import local.vpnsync.model.trimSpaces
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.fetch
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.SheetAction
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.palette
import local.vpnsync.ui.relative

// MARK: the subscription address

/**
 * The device's subscription address (vpn-sub), or why it has none. Loaded by the device's sheet, not by its section,
 * as the iPhone's is.
 */
class DeviceSubscription {
    var state by mutableStateOf<Subscription?>(null); private set
    var address by mutableStateOf<String?>(null); private set
    var note by mutableStateOf<String?>(null); private set
    var loading by mutableStateOf(false); private set

    suspend fun load(device: String, server: String, store: Store) = work {
        val r = store.run(server, "/usr/local/sbin/vpn-sub status", timeout = 30)
        val s = if (r.code == 0) Subscription.parse(r.text) else null
        if (s == null) {
            note = if (r.tooOld("vpn-sub", "status")) toolsTooOld(server) else r.reason("vpn-sub")
            return@work
        }
        state = s
        if (!s.on) {
            note = tr("Subscriptions are off on %@. Turn them on in VPN Sync on the Mac: the + next to its services.", server)
            return@work
        }
        fetch("link", device, server, store)
    }

    /** A new address; the old one stops working. */
    suspend fun rotate(device: String, server: String, store: Store) = work { fetch("rotate", device, server, store) }

    private suspend fun work(what: suspend () -> Unit) {
        if (loading) return
        loading = true; note = null
        try { what() } catch (e: CancellationException) { throw e } catch (e: Exception) { note = said(e) } finally { loading = false }
    }

    private suspend fun fetch(what: String, device: String, server: String, store: Store) {
        val r = store.run(server, "/usr/local/sbin/vpn-sub $what ${shellQuoted(device)}", timeout = 60)
        val a = if (r.code == 0) Subscription.address(r.text) else null
        if (a != null) address = a
        else if (r.code == Subscription.noLinks) { address = null; note = Subscription.noLinksText(device, server) }
        else note = r.reason("vpn-sub")
    }
}

/** Turning subscriptions on is for the Mac. */
@Composable
internal fun SubscriptionSection(store: Store, sub: DeviceSubscription, server: String, device: String) {
    val sheets = LocalSheets.current
    val address = sub.address
    FormSection(
        header = tr("Subscription"),
        footer = if (address != null) Subscription.about + "\n" + Subscription.secret else null,
    ) {
        if (sub.loading) row { ProgressRow(tr("Getting the address…")) }
        if (address != null) {
            row {
                Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 4.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    LucideIcon("link.badge.plus", size = 20.dp, tint = MaterialTheme.colorScheme.primary)
                    Text(tr("Subscription address"), fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(start = 12.dp))
                    IconAction("qrcode", tr("QR code of the subscription address")) { openQR(sheets, device, address) }
                    IconAction("doc.on.doc", tr("Copy Address")) { store.copySecret(address, tr("Subscription address copied")) }
                    if (store.canShareText) IconAction("square.and.arrow.up", tr("Share the subscription address")) { store.shareText(address) }
                }
            }
            row {
                ActionRow(tr("New Address…"), "arrow.triangle.2.circlepath", enabled = !sub.loading) {
                    sheets.confirm(
                        tr("Make a new address for %@?", device),
                        tr("The old address stops working at once. Apps that use it need the new one; what they already loaded keeps working."),
                        tr("Make New Address"),
                    ) { store.launchWork { sub.rotate(device, server, store) } }
                }
            }
        }
        sub.state?.certificateProblem(store.clock())?.let { p -> row { NoteRow(p, palette.warning) } }
        sub.note?.let { n -> row { NoteRow(n) } }
    }
}

// MARK: the setup link

/** Loaded by the device's sheet, like its subscription. */
class DeviceSetupLink {
    var open by mutableStateOf<SetupLink.Invite?>(null); private set
    var address by mutableStateOf<String?>(null); private set
    var note by mutableStateOf<String?>(null); private set
    var working by mutableStateOf(false); private set
    /** The server's tools have setup links. */
    var known by mutableStateOf(false); private set

    suspend fun load(device: String, server: String, store: Store) {
        try { read(device, server, store) } catch (e: CancellationException) { throw e } catch (e: Exception) { note = said(e) }
    }

    private suspend fun read(device: String, server: String, store: Store) {
        val out = store.newTool(server, "vpn-sub", "invites", timeout = 30)
        known = true; note = null
        open = SetupLink.invite(out, device)
        if (open == null) address = null
    }

    suspend fun make(device: String, hours: Int, server: String, store: Store) = work {
        val out = store.newTool(server, "vpn-sub", "invite", "${shellQuoted(device)} --hours $hours", timeout = 60)
        val a = SetupLink.address(out) ?: throw StoreError.Failed(tr("The server made no link."))
        try { read(device, server, store) } catch (e: CancellationException) { throw e } catch (_: Exception) {}
        address = a
    }

    suspend fun takeBack(device: String, server: String, store: Store) = work {
        store.newTool(server, "vpn-sub", "uninvite", shellQuoted(device), timeout = 60)
        address = null
        read(device, server, store)
    }

    private suspend fun work(what: suspend () -> Unit) {
        if (working) return
        working = true; note = null
        try { what() } catch (e: CancellationException) { throw e } catch (e: Exception) { note = said(e) } finally { working = false }
    }
}

/** How long a setup link can be opened: "1 hour", "24 hours", "3 days". */
internal fun span(h: Int): String =
    if (h < 48) (if (h == 1) tr("1 hour") else tr("%lld hours", h)) else tr("%lld days", h / 24)

/** Nothing while subscriptions are off: the subscription section above says so. */
@Composable
internal fun SetupLinkSection(store: Store, setup: DeviceSetupLink, sub: DeviceSubscription, server: String, device: String, title: String) {
    if (sub.state?.on != true || !(setup.known || setup.note != null)) return
    val sheets = LocalSheets.current
    var hours by remember { mutableIntStateOf(24) }
    val a = setup.address
    val o = setup.open
    FormSection(
        header = tr("Setup link"),
        footer = if (setup.known) (if (o == null) SetupLink.about else SetupLink.about + " " + tr("A new link replaces the one before.")) else null,
    ) {
        if (a != null) {
            row {
                Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 4.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    LucideIcon("wand.and.stars", size = 20.dp, tint = MaterialTheme.colorScheme.primary)
                    Text(tr("Setup link"), fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).padding(start = 12.dp))
                    IconAction("qrcode", tr("QR code of the setup link")) { openQR(sheets, device, a) }
                    IconAction("doc.on.doc", tr("Copy Setup Link")) { store.copySecret(a, tr("Setup link copied")) }
                    if (store.canShareText) IconAction("square.and.arrow.up", tr("Share the setup link")) { store.shareText(a) }
                }
            }
        }
        if (o != null) {
            row {
                NoteRow(o.opened?.let { tr("Opened %@. It's gone 15 minutes after that.", relative(it, store.clock())) }
                    ?: tr("Can be opened until %@.", abbreviatedDateTime(o.ends)))
            }
            row {
                ActionRow(tr("Take It Back"), "xmark.circle", destructive = true, enabled = !setup.working) {
                    sheets.confirm(
                        tr("Take back %@'s setup link?", title),
                        tr("The link stops working at once. Profiles that were already downloaded keep working."),
                        tr("Take It Back"),
                    ) { store.launchWork { setup.takeBack(device, server, store) } }
                }
            }
        }
        if (setup.known) {
            row { MenuPicker(tr("Can be opened for"), listOf(1, 6, 24, 72, 168).map { it to span(it) }, hours) { hours = it } }
            row {
                ActionRow(if (o == null) tr("Make Setup Link") else tr("Make a New One"), "wand.and.stars", enabled = !setup.working) {
                    store.launchWork { setup.make(device, hours, server, store) }
                }
            }
        }
        if (setup.working) row { ProgressRow(tr("One moment…")) }
        setup.note?.let { n -> row { NoteRow(n) } }
    }
}

// MARK: guest pass

private val deviceName = Regex("^[A-Za-z0-9_][A-Za-z0-9_-]{0,14}$")

/** Runs a step whose failure is only a note; cancelling still cancels. */
internal suspend fun <T> attempt(block: suspend () -> T): T? =
    try { block() } catch (e: CancellationException) { throw e } catch (_: Exception) { null }

/** A white-on-card pair: a setup link as a QR code, with copy and share. */
@Composable
internal fun LinkRows(store: Store, link: String, copyLabel: String, copiedToast: String) {
    FormSection {
        row { Column(Modifier.fillMaxWidth().padding(16.dp)) { QRImage(link, maxWidth = 240.dp) } }
        row { ActionRow(copyLabel, "doc.on.doc") { store.copySecret(link, copiedToast) } }
        if (store.canShareText) row { ActionRow(tr("Share Setup Link"), "square.and.arrow.up") { store.shareText(link) } }
    }
}

/** One-tap temporary guest pass: creates a device, sets its last day and optional data cap, and makes a 24-hour one-time setup link. */
fun openGuestPassSheet(sheets: Sheets, store: Store, server: String, live: ServerLive) {
    val m = GuestPassModel(sheets, store, server, live)
    m.me = sheets.open(
        tr("Guest Pass"), tr("Cancel"),
        SheetAction(tr("Create"), enabled = { !m.working && m.cleanName.isNotEmpty() && m.problem == null }) { m.start() },
    ) { GuestPassForm(m) }
}

internal class GuestPassModel(val sheets: Sheets, val store: Store, val server: String, val live: ServerLive) {
    var me: Sheet? = null
    var name by mutableStateOf(GuestPass.nextName(live.allDevices.map { it.name }))
    var days by mutableIntStateOf(7)
    var capGB by mutableIntStateOf(10)
    var working by mutableStateOf(false)
    var stepText by mutableStateOf("")
    var error by mutableStateOf<String?>(null)

    val cleanName: String get() = name.trimSpaces()
    val problem: String? get() {
        val n = cleanName
        if (n.isEmpty()) return null
        if (!deviceName.matches(n)) return tr("Use 1–15 letters, numbers, - or _, not starting with -.")
        if (live.allDevices.any { it.name.lowercase() == n.lowercase() }) return tr("%@ already exists.", n)
        return null
    }
    val lastDay: String get() = ServerDay.label(GuestPass.lastDay(days, store.clock()))

    fun start() {
        if (working) return
        working = true            // from the tap on: a second tap doesn't make a second device
        store.launchWork { create() }
    }

    private suspend fun create() {
        val dev = cleanName
        error = null
        try {
            stepText = tr("Creating %@…", dev)
            store.tool(server, "/usr/local/sbin/vpn-add-client ${shellQuoted(dev)}", timeout = 140)
            // a guest pass, which guest cleanup may remove (older servers don't know it)
            attempt { store.newTool(server, "vpn-usage", "guest", shellQuoted(dev), timeout = 30) }
            val notes = mutableListOf<String>()
            stepText = tr("Setting last day…")
            val tz = ZoneId.systemDefault().id
            try { store.newTool(server, "vpn-usage", "expire", "${shellQuoted(dev)} ${GuestPass.lastDay(days, store.clock())} --tz ${shellQuoted(tz)}", timeout = 30) }
            catch (e: CancellationException) { throw e } catch (e: Exception) { notes += said(e) }
            if (capGB > 0) {
                stepText = tr("Setting data cap…")
                try { store.newTool(server, "vpn-usage", "limit", "${shellQuoted(dev)} --monthly ${capGB}G --pause --tz ${shellQuoted(tz)}", timeout = 30) }
                catch (e: CancellationException) { throw e } catch (e: Exception) { notes += said(e) }
            }
            stepText = tr("Making setup link…")
            val link = attempt { store.newTool(server, "vpn-sub", "invite", "${shellQuoted(dev)} --hours 24", timeout = 60) }?.let { SetupLink.address(it) }
            live.refreshDevices()
            live.refreshUsage()
            working = false
            // the link is shown now and not again: the result opens even if the form was closed meanwhile
            val expires = lastDay + (if (capGB > 0) tr(" · %lld GB cap", capGB) else "")
            if (sheets.isTop(me)) sheets.close(me)
            sheets.show(tr("Guest Pass")) { GuestPassResult(store, dev, expires, link, notes.joinToString(" ").ifEmpty { null }) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = said(e)
        } finally {
            working = false
        }
    }
}

@Composable
private fun GuestPassForm(m: GuestPassModel) {
    BusyOverlay(m.working) {
        Column {
            FormSection(
                footer = m.problem ?: tr("Pauses automatically after %@%@.", m.lastDay, if (m.capGB > 0) tr(" or at %lld GB", m.capGB) else ""),
                footerColor = if (m.problem != null) palette.danger else null,
            ) {
                row { RowTextField(m.name, { m.name = it }, "guest-1", RowPadding.fillMaxWidth(), enabled = !m.working) }
                row { MenuPicker(tr("Duration"), listOf(0 to tr("Today"), 3 to tr("3 days"), 7 to tr("7 days"), 30 to tr("30 days")), m.days) { m.days = it } }
                row { MenuPicker(tr("Data cap"), listOf(0 to tr("None"), 5 to "5 GB", 10 to "10 GB", 25 to "25 GB", 50 to "50 GB"), m.capGB) { m.capGB = it } }
            }
            if (m.working) FormSection { row { ProgressRow(m.stepText) } }
            FormError(m.error)
        }
    }
}

@Composable
private fun GuestPassResult(store: Store, dev: String, expires: String, link: String?, notes: String?) {
    Column {
        FormSection {
            row {
                Row(RowPadding.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LucideIcon("checkmark.circle.fill", size = 20.dp, tint = palette.online)
                    Text(tr("%@ is ready", dev), fontSize = 16.sp, color = palette.online)
                }
            }
            row { NoteRow(tr("Expires after %@.", expires)) }
        }
        if (link != null) {
            Spacer(Modifier.padding(top = 2.dp))
            Text(tr("One-Time Setup Link"), fontSize = 14.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
                fontWeight = androidx.compose.ui.text.font.FontWeight.SemiBold, modifier = Modifier.padding(start = 12.dp, top = 14.dp, bottom = 6.dp))
            LinkRows(store, link, tr("Copy Setup Link"), tr("Setup link copied"))
        } else {
            FormSection { row { NoteRow(tr("Open %@ from the Devices list to share its WireGuard QR code or turn on Subscriptions for one-time setup links.", dev)) } }
        }
        if (notes != null) FormSection { row { NoteRow(notes, palette.warning) } }
    }
}

// MARK: one device on every server

/** Combines one device's Reality / add-on share links across every server on this device. */
fun openMultiServerLinks(sheets: Sheets, store: Store) {
    val m = MultiLinksModel(store)
    sheets.show(tr("Multi-Server Links")) { MultiLinksForm(m) }
}

internal class MultiLinksModel(val store: Store) {
    var picked by mutableStateOf(candidates.firstOrNull() ?: "")
    var loading by mutableStateOf(false)
    var links by mutableStateOf<List<String>>(emptyList())
    var matched by mutableIntStateOf(0)
    var error by mutableStateOf<String?>(null)

    val candidates: List<String> get() {
        val counts = mutableMapOf<String, Int>()
        for (s in store.servers) for (d in store.live[s.name]?.allDevices ?: emptyList()) counts[d.name] = (counts[d.name] ?: 0) + 1
        return counts.keys.sortedWith { a, b ->
            if (counts[a] != counts[b]) (counts[b] ?: 0) - (counts[a] ?: 0) else localizedStandardCompare(a, b)
        }
    }

    fun pick(device: String) { picked = device; links = emptyList(); error = null }

    fun gather() {
        val dev = picked
        if (dev.isEmpty() || loading) return
        loading = true; error = null; links = emptyList(); matched = 0
        store.launchWork {
            try {
                val collected = mutableListOf<Pair<String, List<String>>>()
                for (s in store.servers) {
                    val files = attempt { Profiles.fetch(dev, s.name, store) } ?: continue
                    val uris = files.filter { it.url.extension == "txt" }.flatMap { f -> (profileText(f) ?: "").lines().filter { it.isNotBlank() } }
                    if (uris.isNotEmpty()) collected += Pair(s.name, uris)
                }
                Profiles.clear(store.profilesDir)
                matched = collected.size
                links = GuestPass.combineLinks(collected)
                if (links.isEmpty()) error = tr("No Reality or add-on links found for %@ on any server.", dev)
            } finally { loading = false }
        }
    }
}

@Composable
private fun MultiLinksForm(m: MultiLinksModel) {
    val store = m.store
    Column {
        val candidates = m.candidates
        if (candidates.isEmpty()) {
            FormSection { row { NoteRow(tr("No devices loaded yet. Open a server first.")) } }
        } else {
            FormSection(footer = tr("Fetches %@'s Reality, Hysteria2, Shadowsocks and TUIC links across all %lld servers so you can import them together.",
                if (m.picked.isEmpty()) tr("the device") else m.picked, store.servers.size)) {
                row { MenuPicker(tr("Device"), candidates.map { it to it }, m.picked) { m.pick(it) } }
                row { ActionRow(tr("Gather Links"), "arrow.down.circle", enabled = !m.loading && m.picked.isNotEmpty()) { m.gather() } }
            }
            if (m.loading) FormSection { row { ProgressRow(tr("Fetching links from servers…")) } }
            FormError(m.error)
            if (m.links.isNotEmpty()) {
                FormSection {
                    row {
                        Text(tr("%lld links across %@", m.links.size, if (m.matched == 1) tr("1 server") else tr("%lld servers", m.matched)),
                            fontSize = 15.sp, fontWeight = androidx.compose.ui.text.font.FontWeight.Medium, modifier = RowPadding)
                    }
                    row { ActionRow(tr("Copy All Links"), "doc.on.doc") { store.copySecret(m.links.joinToString("\n"), tr("Copied %lld links", m.links.size)) } }
                    if (store.canShareText) row { ActionRow(tr("Share Links"), "square.and.arrow.up") { store.shareText(m.links.joinToString("\n")) } }
                }
            }
        }
    }
}

// MARK: lost device

/** The lost-device button: revokes old keys, rotates the subscription address, and makes a fresh 24-hour setup link. */
internal fun openLostDevice(sheets: Sheets, store: Store, server: String, device: String, live: ServerLive) {
    val m = LostDeviceModel(sheets, store, server, device, live)
    m.me = sheets.open(
        tr("Lost Device"), tr("Cancel"),
        SheetAction(tr("Revoke & Re-issue"), enabled = { !m.working }) { m.start() },
    ) { LostDeviceForm(m) }
}

internal class LostDeviceModel(val sheets: Sheets, val store: Store, val server: String, val device: String, val live: ServerLive) {
    var me: Sheet? = null
    var working by mutableStateOf(false)
    var stepText by mutableStateOf("")
    var error by mutableStateOf<String?>(null)

    fun start() {
        if (working) return
        working = true
        store.launchWork { execute() }
    }

    private suspend fun execute() {
        error = null
        try {
            stepText = tr("Revoking old keys…")
            store.newTool(server, "vpn-rekey", shellQuoted(device), "", timeout = 140)
            stepText = tr("Rotating subscription…")
            attempt { store.newTool(server, "vpn-sub", "rotate", shellQuoted(device), timeout = 40) }
            stepText = tr("Creating new setup link…")
            val link = attempt { store.newTool(server, "vpn-sub", "invite", "${shellQuoted(device)} --hours 24", timeout = 60) }?.let { SetupLink.address(it) }
            live.refreshDevices()
            working = false
            if (sheets.isTop(me)) sheets.close(me)
            sheets.show(tr("Lost Device")) { LostDeviceResult(store, server, device, link) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = said(e)
        } finally {
            working = false
        }
    }
}

@Composable
private fun LostDeviceForm(m: LostDeviceModel) {
    BusyOverlay(m.working) {
        Column {
            FormSection(
                footer = tr("The lost device will be disconnected immediately and its old profiles will stop working permanently."),
                footerColor = palette.danger,
            ) {
                row {
                    Text(
                        tr("Immediately revokes %@'s OpenVPN certificate, replaces its WireGuard, Reality and add-on keys, rotates its subscription link, and creates a fresh setup link for the replacement device.", m.live.title(m.device)),
                        fontSize = 15.sp, modifier = RowPadding.fillMaxWidth(),
                    )
                }
            }
            if (m.working) FormSection { row { ProgressRow(m.stepText) } }
            FormError(m.error)
        }
    }
}

@Composable
private fun LostDeviceResult(store: Store, server: String, device: String, link: String?) {
    Column {
        FormSection {
            row {
                Row(RowPadding.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LucideIcon("checkmark.circle.fill", size = 20.dp, tint = palette.online)
                    Text(tr("Old keys revoked & new keys ready"), fontSize = 16.sp, color = palette.online)
                }
            }
            row { NoteRow(tr("The lost device can no longer connect to %@.", server)) }
        }
        if (link != null) {
            Text(tr("New One-Time Setup Link"), fontSize = 14.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
                fontWeight = androidx.compose.ui.text.font.FontWeight.SemiBold, modifier = Modifier.padding(start = 12.dp, top = 14.dp, bottom = 6.dp))
            LinkRows(store, link, tr("Copy New Setup Link"), tr("Setup link copied"))
        } else {
            FormSection { row { NoteRow(tr("Open %@ again to share its new WireGuard QR code or turn on Subscriptions for one-time setup links.", device)) } }
        }
    }
}
