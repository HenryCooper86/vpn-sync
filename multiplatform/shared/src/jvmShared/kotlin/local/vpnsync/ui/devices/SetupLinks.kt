// A device's subscription address and one-time setup link, the guest pass, one device's links on every server, and
// the lost-device button (SetupLinkViews.swift and the subscription parts of DeviceViews.swift).
package local.vpnsync.ui.devices

import local.vpnsync.ui.LocalRemote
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
import kotlinx.coroutines.CancellationException
import local.vpnsync.Strings
import local.vpnsync.link.KeysChange
import local.vpnsync.link.changingKeys
import local.vpnsync.model.GuestPass
import local.vpnsync.model.NotSent
import local.vpnsync.model.Profiles
import local.vpnsync.model.ServerDay
import local.vpnsync.model.SSHError
import local.vpnsync.model.SetupLink
import local.vpnsync.model.StoreError
import local.vpnsync.model.Subscription
import local.vpnsync.model.abbreviatedDateTime
import local.vpnsync.model.answerLost
import local.vpnsync.model.localizedStandardCompare
import local.vpnsync.model.notDone
import local.vpnsync.model.reason
import local.vpnsync.model.shellQuoted
import local.vpnsync.model.tooOld
import local.vpnsync.model.toolsTooOld
import local.vpnsync.model.trimSpaces
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.followRelayed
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
    /** The device's own page: what it used and has left, for whoever uses it. Its secret opens the page, not the VPN. */
    var page by mutableStateOf<String?>(null); private set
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
        if (a != null) {
            // (a new address has a new page; older tools have no page, and the address is there all the same)
            address = a; page = null
            page = attempt { store.newTool(server, "vpn-sub", "page", shellQuoted(device), timeout = 60) }?.let { Subscription.page(it) }
        }
        else if (r.code == Subscription.noLinks) { address = null; page = null; note = Subscription.noLinksText(device, server) }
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
            sub.page?.let { page -> row { PageRow(store, page) { openQR(sheets, device, page, tr("Scan to open its page"), tr("Anyone with this code sees what the device used and has left. Show it only to whoever uses it.")) } } }
            row {
                ActionRow(tr("New Address…"), "arrow.triangle.2.circlepath", enabled = !sub.loading) {
                    sheets.confirm(
                        tr("Make a new address for %@?", device),
                        tr("The old address stops working at once. Apps that use it need the new one; what they already loaded keeps working."),
                        tr("Make New Address"),
                    ) { store.launchChange { sub.rotate(device, server, store) } }
                }
            }
        }
        sub.state?.certificateProblem(store.clock())?.let { p -> row { NoteRow(p, palette.warning) } }
        sub.note?.let { n -> row { NoteRow(n) } }
    }
}

/** The device's own page: open it, copy its link, share it. */
@Composable
private fun PageRow(store: Store, page: String, onCode: () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 4.dp, bottom = 4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            LucideIcon("file-text", size = 20.dp, tint = MaterialTheme.colorScheme.primary)
            Text(tr("Its own page shows what it used and has left."), fontSize = 14.sp, lineHeight = 18.sp, modifier = Modifier.weight(1f).padding(start = 12.dp, end = 4.dp))
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End, verticalAlignment = Alignment.CenterVertically) {
            if (LocalRemote.current) IconAction("qrcode", tr("QR code of the device's page"), onClick = onCode)
            IconAction("external-link", tr("Open the device's page")) { store.platform.openUrl(page) }
            IconAction("doc.on.doc", tr("Copy the link to the device's page")) { store.copySecret(page, tr("Copied")) }
            if (store.canShareText) IconAction("square.and.arrow.up", tr("Share the link to the device's page")) { store.shareText(page) }
        }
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

    /** A link made elsewhere (Connect Automatically) took the place of this one. */
    suspend fun replaced(device: String, server: String, store: Store) {
        address = null
        load(device, server, store)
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

/**
 * Nothing while subscriptions are off: the subscription section above says so. [onAuto] (null for a device that can't):
 * Connect Automatically…, which stands here either way, since its own sheet says what it needs.
 */
@Composable
internal fun SetupLinkSection(store: Store, setup: DeviceSetupLink, sub: DeviceSubscription, server: String, device: String, title: String, onAuto: (() -> Unit)? = null) {
    val auto: (@Composable () -> Unit)? = onAuto?.let { { ActionRow(tr("Connect Automatically…"), "wifi", onClick = it) } }
    if (sub.state?.on != true || !(setup.known || setup.note != null)) {
        if (auto != null) FormSection { row(auto) }
        return
    }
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
                    ) { store.launchChange { setup.takeBack(device, server, store) } }
                }
            }
        }
        if (setup.known) {
            row { MenuPicker(tr("Can be opened for"), listOf(1, 6, 24, 72, 168).map { it to span(it) }, hours) { hours = it } }
            row {
                ActionRow(if (o == null) tr("Make Setup Link") else tr("Make a New One"), "wand.and.stars", enabled = !setup.working) {
                    store.launchChange { setup.make(device, hours, server, store) }
                }
            }
        }
        auto?.let { row(it) }
        if (setup.working) row { ProgressRow(tr("One moment…")) }
        setup.note?.let { n -> row { NoteRow(n) } }
    }
}

// MARK: guest pass

private val deviceName = Regex("^[A-Za-z0-9_][A-Za-z0-9_-]{0,14}$")

/** Runs a step whose failure is only a note; cancelling still cancels. */
internal suspend fun <T> attempt(block: suspend () -> T): T? =
    try { block() } catch (e: CancellationException) { throw e } catch (_: Exception) { null }

/** What a link calls itself, after its #. */
private fun linkName(link: String): String? = link.substringAfterLast('#', "").takeIf { it.isNotEmpty() }?.let { runCatching { java.net.URLDecoder.decode(it.replace("+", "%2B"), "UTF-8") }.getOrNull() }

/** A white-on-card pair: a setup link as a QR code, with copy and share. */
@Composable
internal fun LinkRows(store: Store, link: String, copyLabel: String, copiedToast: String) {
    FormSection {
        row { Column(Modifier.fillMaxWidth().padding(16.dp)) { QRImage(link, maxWidth = 240.dp) } }
        if (!store.platform.tv) row { ActionRow(copyLabel, "doc.on.doc") { store.copySecret(link, copiedToast) } }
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
        store.launchChange { create() }
    }

    private suspend fun create() {
        val dev = cleanName
        error = null
        try {
            stepText = tr("Creating %@…", dev)
            live.refreshDevices()             // made elsewhere meanwhile: that one isn't this guest's
            if (problem != null) return
            try {
                store.tool(server, "/usr/local/sbin/vpn-add-client ${shellQuoted(dev)}", timeout = 140)
                created = dev
                finish(dev, GuestRule.entries)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (created != null) throw e
                // with its answer lost, the device may be there all the same: the server says so once it's done with it
                if (answerLost(e)) store.waitForTools(server, 60)
                val read = live.refreshDevices()
                if (live.allDevices.none { it.name == dev }) {
                    error = if (answerLost(e) && !read) tr("%@ %@ may have been made on %@ all the same: check its devices in VPN Sync before trying again.", said(e), dev, server) else said(e)
                    return
                }
                created = dev
                if (answerLost(e)) finish(dev, GuestRule.entries)
                else {          // one of its VPNs failed: whether to keep it is yours to say
                    missing = GuestRule.entries.filter { it != GuestRule.Cap || capGB > 0 }
                    error = said(e)
                }
            }
            working = false
            // the link is shown now and not again: the result opens even if the form was closed meanwhile
            if (sheets.isTop(me)) sheets.close(me)
            resultSheet = sheets.show(tr("Guest Pass")) { GuestPassResult(this@GuestPassModel) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = said(e)
        } finally {
            working = false
        }
    }

    /**
     * The last day, the cap and the mark, then the setup link for a guest that has its limits. What the server has
     * counts, not the answer that didn't come: [missing] is what it still lacks.
     */
    suspend fun finish(dev: String, rules: List<GuestRule>) {
        working = true; error = null
        try {
            val r = store.setGuestRules(server, dev, rules, days, capGB) { stepText = if (it == GuestRule.Cap) tr("Setting data cap…") else tr("Setting last day…") }
            live.refreshDevices()
            live.refreshUsage()
            val u = live.usage
            missing = r.first.filter {
                when (it) {
                    GuestRule.LastDay -> u?.expiry?.get(dev) != GuestPass.lastDay(days, store.clock())
                    GuestRule.Cap -> u?.limits?.get(dev)?.let { l -> l.monthly == capGB.toLong() shl 30 && l.pauses } != true
                    GuestRule.Mark -> true
                }
            }
            error = if (missing.isEmpty()) null else r.second
            if (GuestRule.LastDay !in missing && GuestRule.Cap !in missing) {
                stepText = tr("Making setup link…")
                link = attempt { store.newTool(server, "vpn-sub", "invite", "${shellQuoted(dev)} --hours 24", timeout = 60) }?.let { SetupLink.address(it) }
            }
        } finally { working = false }
    }

    /** Takes the half-made guest back. */
    fun removeIt() {
        val dev = created ?: return
        working = true
        store.launchChange { try { if (live.remove(listOf(dev))) sheets.close(resultSheet) } finally { working = false } }
    }

    var created by mutableStateOf<String?>(null)
    var missing by mutableStateOf<List<GuestRule>>(emptyList())
    var link by mutableStateOf<String?>(null)
    var resultSheet: Sheet? = null
}

/** What makes a device a guest's: its last day, its data cap, and the mark that guest cleanup goes by. */
internal enum class GuestRule {
    LastDay, Cap, Mark;

    /** What it means that it's missing. */
    val missing: String get() = when (this) {
        LastDay -> tr("It has no last day: its internet doesn't end by itself.")
        Cap -> tr("It has no data cap.")
        Mark -> tr("It isn't marked as a guest pass, so cleaning up expired guests leaves it there.")
    }
}

/**
 * Sets them on a guest's new device. What fails is tried once more (a connection that was gone is dialled again by the
 * store). Gives what is still missing then, and why.
 */
internal suspend fun Store.setGuestRules(
    server: String, dev: String, rules: List<GuestRule>, days: Int, capGB: Int, step: (GuestRule) -> Unit = {},
): Pair<List<GuestRule>, String?> {
    var left = rules.filter { it != GuestRule.Cap || capGB > 0 }
    var why: String? = null
    for (again in listOf(false, true)) {
        if (left.isEmpty()) break
        why = null
        val failed = mutableListOf<GuestRule>()
        var unreachable = false
        for (r in left) {
            if (unreachable) { failed += r; continue }
            step(r)
            try {
                when (r) {
                    GuestRule.LastDay -> newTool(server, "vpn-usage", "expire", "${shellQuoted(dev)} ${GuestPass.lastDay(days, clock())}${timeZoneArg()}", timeout = 30)
                    GuestRule.Cap -> newTool(server, "vpn-usage", "limit", "${shellQuoted(dev)} --monthly ${capGB}G --action pause${timeZoneArg()}", timeout = 30)
                    GuestRule.Mark -> newTool(server, "vpn-usage", "guest", shellQuoted(dev), timeout = 30)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // (older servers don't know the mark, nor the cleanup that goes by it)
                if (r == GuestRule.Mark && e.message == toolsTooOld(server)) continue
                failed += r; why = why ?: said(e)
                unreachable = e is NotSent || e is SSHError.Closed
            }
        }
        left = failed
    }
    return left to (if (left.isEmpty()) null else why)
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
private fun GuestPassResult(m: GuestPassModel) {
    val dev = m.created ?: return
    val link = m.link
    Column {
        if (m.missing.isEmpty()) {
            FormSection {
                row {
                    Row(RowPadding.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        LucideIcon("checkmark.circle.fill", size = 20.dp, tint = palette.online)
                        Text(tr("%@ is ready", dev), fontSize = 16.sp, color = palette.online)
                    }
                }
                val expires = m.lastDay + (if (m.capGB > 0) tr(" · %lld GB cap", m.capGB) else "")
                row { NoteRow(tr("Expires after %@.", expires)) }
            }
        } else {
            FormSection {
                row {
                    Row(RowPadding.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        LucideIcon("exclamationmark.triangle.fill", size = 20.dp, tint = palette.warning)
                        Text(tr("%@ was made, but isn't set up as a guest", dev), fontSize = 16.sp, color = palette.warning)
                    }
                }
                m.missing.forEach { row { NoteRow(it.missing) } }
                m.error?.let { row { NoteRow(it) } }
                if (m.working) row { ProgressRow(m.stepText) }
                row { ActionRow(tr("Set Again"), "arrow.clockwise", enabled = !m.working) { m.store.launchChange { m.finish(dev, m.missing) } } }
                row { ActionRow(tr("Remove %@", dev), "trash", destructive = true, enabled = !m.working) { m.removeIt() } }
            }
        }
        if (link != null) {
            Spacer(Modifier.padding(top = 2.dp))
            Text(tr("One-Time Setup Link"), fontSize = 14.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
                fontWeight = androidx.compose.ui.text.font.FontWeight.SemiBold, modifier = Modifier.padding(start = 12.dp, top = 14.dp, bottom = 6.dp))
            LinkRows(m.store, link, tr("Copy Setup Link"), tr("Setup link copied"))
        } else if (m.missing.isEmpty()) {
            FormSection { row { NoteRow(tr("Open %@ from the Devices list to share its WireGuard QR code or turn on Subscriptions for one-time setup links.", dev)) } }
        }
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
    val sheets = LocalSheets.current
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
                    if (store.platform.tv) for ((i, link) in m.links.withIndex()) row { NavRow("qrcode", linkName(link) ?: tr("Link %lld", i + 1), null) { openQR(sheets, m.picked, link) } }
                    else row { ActionRow(tr("Copy All Links"), "doc.on.doc") { store.copySecret(m.links.joinToString("\n"), tr("Copied %lld links", m.links.size)) } }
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
        // (this device may be the one, and on that VPN)
        // (working also when the change wasn't made: a password window of the computer's was closed)
        store.launchChange { try { store.changingKeys(server, listOf(device), removes = false) { execute() } } finally { working = false } }
    }

    private suspend fun execute(): KeysChange {
        error = null
        var rekeyed = false
        var sent = true
        try {
            stepText = tr("Revoking old keys…")
            store.newTool(server, "vpn-rekey", shellQuoted(device), "", timeout = 140)
            rekeyed = true
            val left = store.followRelayed(server, listOf(device), rekey = true)
            stepText = tr("Rotating subscription…")
            attempt { store.newTool(server, "vpn-sub", "rotate", shellQuoted(device), timeout = 40) }
            stepText = tr("Creating new setup link…")
            val link = attempt { store.newTool(server, "vpn-sub", "invite", "${shellQuoted(device)} --hours 24", timeout = 60) }?.let { SetupLink.address(it) }
            live.refreshDevices()
            working = false
            if (sheets.isTop(me)) sheets.close(me)
            sheets.show(tr("Lost Device")) { LostDeviceResult(store, server, device, link, left) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // (the keys may have been made all the same: where it comes out of another server is said)
            sent = rekeyed || e !is NotSent
            val left = if (e !is NotSent && !rekeyed) store.followRelayed(server, listOf(device), rekey = true, made = false) else null
            error = listOfNotNull(notDone(e), left).joinToString(" ")
        } finally {
            working = false
        }
        return if (rekeyed) KeysChange.Done else if (sent) KeysChange.Unsure else KeysChange.NotDone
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
            m.store.thisDevice?.blockLifts(m.store, m.server, listOf(m.device))?.let { note -> FormSection { row { NoteRow(note, palette.warning) } } }
            if (m.working) FormSection { row { ProgressRow(m.stepText) } }
            FormError(m.error)
        }
    }
}

@Composable
private fun LostDeviceResult(store: Store, server: String, device: String, link: String?, left: String?) {
    Column {
        FormSection {
            row {
                Row(RowPadding.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    LucideIcon("checkmark.circle.fill", size = 20.dp, tint = palette.online)
                    Text(tr("Old keys revoked & new keys ready"), fontSize = 16.sp, color = palette.online)
                }
            }
            row { NoteRow(tr("The lost device can no longer connect to %@.", server)) }
            // (where it came out of another server too, and that one couldn't be told)
            if (left != null) row { Text(left, fontSize = 14.sp, lineHeight = 19.sp, color = palette.warning, modifier = RowPadding.fillMaxWidth()) }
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
