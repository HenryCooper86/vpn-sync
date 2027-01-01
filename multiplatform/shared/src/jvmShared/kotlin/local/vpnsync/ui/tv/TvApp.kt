// The TV app's screens (docs/tv-app.md): connect, and get a profile from a phone or computer.
package local.vpnsync.ui.tv

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import local.vpnsync.link.LinkType
import local.vpnsync.model.formatBytes
import local.vpnsync.model.sentences
import local.vpnsync.model.formatLasted
import local.vpnsync.resources.Res
import local.vpnsync.resources.app_picture
import local.vpnsync.store.Updating
import local.vpnsync.tr
import local.vpnsync.tv.TvCode
import local.vpnsync.tv.TvEntry
import local.vpnsync.tv.TvLink
import local.vpnsync.tv.TvModel
import local.vpnsync.tv.TvNote
import local.vpnsync.tv.TvServers
import local.vpnsync.tv.TvUpdate
import local.vpnsync.ui.BackPress
import local.vpnsync.ui.ForRemote
import local.vpnsync.ui.REMOTE_EDGES
import local.vpnsync.ui.RemoteScroll
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.VPNSyncTheme
import local.vpnsync.ui.backdrop
import local.vpnsync.ui.devices.QRImage
import local.vpnsync.ui.link.typeAbout
import local.vpnsync.ui.palette
import local.vpnsync.ui.settings.LicencesContent
import org.jetbrains.compose.resources.painterResource

/** The app. It's always the dusk look: a TV in the evening is no place for a white screen. */
@Composable
fun TvApp(m: TvModel, update: TvUpdate? = null, servers: TvServers? = null) {
    VPNSyncTheme(darkTheme = true) {
        Surface(Modifier.fillMaxSize().backdrop(), color = Color.Transparent, contentColor = MaterialTheme.colorScheme.onBackground) {
            var removing by remember { mutableStateOf<TvEntry?>(null) }
            var typing by remember { mutableStateOf<TvEntry?>(null) }
            val adding = m.adding
            val gone = removing
            val kind = typing?.takeIf { it in m.profiles }
            val page = servers?.page
            // (gone or never sent: no button)
            val manage = servers?.takeIf { it.any }?.let { s -> { s.enter() } }
            // (the licences are in the Settings under Manage Servers; a TV that was sent none has them on its first screen)
            var licences by remember { mutableStateOf(false) }
            val about = if (servers != null && !servers.any) ({ licences = true }) else null
            // (what's managed has pages that go to the edges, and leaves the room itself)
            if (adding == null && servers != null && page is TvServers.Page.Manage) TvServerPages(servers, page)
            else if (adding == null && page == null && licences) TvLicences { licences = false }
            else TvScreen {
                when {
                    adding != null -> { BackPress { m.stopAdding() }; TvAdd(m, adding) }
                    servers != null && page != null -> TvServerPages(servers, page)
                    gone != null -> { BackPress { removing = null }; TvRemove(gone, { m.remove(gone); removing = null }, { removing = null }) }
                    kind != null -> { BackPress { typing = null }; TvTypes(m, kind) { typing = null } }
                    m.profiles.isEmpty() -> TvWelcome(m, update, manage, about)
                    else -> TvHome(m, update, manage, about, { typing = it }) { removing = it }
                }
            }
        }
    }
}

/** The focus starts on what's most likely wanted, so one press of OK does it. */
@Composable
internal fun first(key: Any? = Unit): FocusRequester {
    val f = remember { FocusRequester() }
    // (the button that was pressed is going, and takes the focus with it: asked for until it's there)
    LaunchedEffect(key) { repeat(20) { withFrameNanos { }; if (runCatching { f.requestFocus() }.getOrDefault(false)) return@LaunchedEffect } }
    return f
}

/** The app's own picture in a ring. */
@Composable
private fun AppPicture(ring: Color, modifier: Modifier) =
    Image(painterResource(Res.drawable.app_picture), null, modifier.border(4.dp, ring, CircleShape).padding(7.dp).clip(CircleShape).testTag("tv-picture"))

@Composable
private fun TvWelcome(m: TvModel, update: TvUpdate?, manage: (() -> Unit)?, licences: (() -> Unit)?) {
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        AppPicture(palette.accentInk, Modifier.size(112.dp))
        Text(tr("Put this TV on your VPN"), Modifier.padding(top = 20.dp), fontSize = 38.sp, fontWeight = FontWeight.Bold)
        Text(tr("Your phone or computer sends the TV its own profile. Nothing to type here."), Modifier.padding(top = 10.dp, bottom = 28.dp), fontSize = 19.sp, color = palette.secondary)
        TvButton(tr("Add from Phone or Computer"), "plus", { m.add() }, Modifier.focusRequester(first()).testTag("tv-add"), main = true, size = 22)
        if (manage != null) TvButton(tr("Manage Servers"), "server", manage, Modifier.padding(top = 14.dp).testTag("tv-manage"), size = 20)
        if (licences != null) TvButton(tr("Licences"), "file-text", licences, Modifier.padding(top = 14.dp).testTag("tv-licences"), size = 16)
        if (update?.version != null) TvGroup(null, Modifier.padding(top = 22.dp).width(560.dp)) { TvUpdateRow(update, Modifier) }
    }
}

@Composable
private fun TvHome(m: TvModel, update: TvUpdate?, manage: (() -> Unit)?, licences: (() -> Unit)?, types: (TvEntry) -> Unit, remove: (TvEntry) -> Unit) {
    val chosen = m.chosen ?: return
    Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(36.dp)) {
        // left: how it is, and the one button
        Column(Modifier.weight(1f).fillMaxHeight(), verticalArrangement = Arrangement.Center) {
            val color = when (m.link) { TvLink.Connected -> palette.online; TvLink.Connecting -> palette.accentInk; TvLink.NoAnswer -> palette.warning; TvLink.Off -> palette.offline }
            // (the same room in every state, so nothing moves; connected, the app's own picture in a green ring)
            Box(Modifier.size(128.dp).clip(CircleShape).background(color.copy(alpha = 0.18f)), contentAlignment = Alignment.Center) {
                if (m.link == TvLink.Connected)
                    AppPicture(color, Modifier.fillMaxSize())
                else LucideIcon(when (m.link) { TvLink.NoAnswer -> "shield-alert"; TvLink.Connecting -> "refresh-cw"; else -> "power" }, size = 56.dp, tint = color)
            }
            Column(Modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }) {
                Text(
                    when (m.link) { TvLink.Connected -> tr("Connected"); TvLink.Connecting -> tr("Connecting…"); TvLink.NoAnswer -> tr("No Answer"); TvLink.Off -> tr("Not connected") },
                    Modifier.padding(top = 18.dp).testTag("tv-state"), fontSize = 44.sp, fontWeight = FontWeight.Bold,
                )
                Text(sentence(m, chosen), Modifier.padding(top = 6.dp).testTag("tv-sentence"), fontSize = 19.sp, lineHeight = 26.sp, color = if (m.note != null) palette.warning else palette.secondary)
            }
            TvButton(
                if (m.on) tr("Disconnect") else tr("Connect"), "power", { m.press() },
                Modifier.padding(top = 26.dp).widthIn(min = 250.dp).heightIn(min = 64.dp).focusRequester(first()).testTag("tv-press"), main = !m.on, size = 26,
            )
            val s = m.stats
            // (its place is kept when there's nothing in it, so the button doesn't move)
            Row(Modifier.padding(top = 22.dp).height(26.dp), horizontalArrangement = Arrangement.spacedBy(26.dp)) {
                if (m.link == TvLink.Connected && s != null) {
                    Amount("arrow-down", palette.download, s.received)
                    Amount("arrow-up", palette.upload, s.sent)
                    Uptime(m)
                }
            }
        }
        // right: which server this TV connects through, and apart from that, the rest
        Column(Modifier.weight(1.15f).fillMaxHeight(), verticalArrangement = Arrangement.Center) {
            TvGroup(tr("Connect through"), Modifier.weight(1f, fill = false)) {
                val list = rememberLazyListState()
                LazyColumn(Modifier.weight(1f, fill = false).fades({ list.canScrollBackward }, { list.canScrollForward }), list) {
                    items(m.profiles, key = { it.id }) { e ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            TvRow({ m.choose(e) }, Modifier.weight(1f).semantics { selected = e == chosen }.testTag("tv-server-${e.id}"), Role.RadioButton) { focused ->
                                if (e == chosen) LucideIcon("circle-check", size = 24.dp, tint = if (focused) LocalContentColor.current else palette.online)
                                else Box(Modifier.padding(2.dp).size(20.dp).border(2.dp, LocalContentColor.current.copy(alpha = 0.4f), CircleShape))
                                Column(Modifier.weight(1f)) {
                                    Text(e.server, fontSize = 19.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                    val type = m.use(e)
                                    Text(if (type == null || type == LinkType.WireGuard) tr("as %@", e.device) else tr("as %@, with %@", e.device, type.shown), fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, color = LocalContentColor.current.copy(alpha = 0.7f))
                                }
                            }
                            TvPress({ remove(e) }, Modifier.testTag("tv-remove-${e.id}"), fill = Color.Transparent, edge = false) { focused ->
                                LucideIcon("trash-2", size = 20.dp, label = tr("Remove %@", e.server), tint = LocalContentColor.current.copy(alpha = if (focused) 1f else 0.45f))
                            }
                        }
                    }
                }
                // (only where there is something to choose, or the chosen type is gone)
                if (m.has(chosen).size > 1 || m.use(chosen) !in m.has(chosen)) TvRow({ types(chosen) }, Modifier.testTag("tv-type")) { focused ->
                    LucideIcon("shield", size = 24.dp)
                    TvName(tr("Connect with"))
                    Text(m.use(chosen)?.shown ?: tr("Choose…"), fontSize = 17.sp, color = LocalContentColor.current.copy(alpha = 0.7f))
                    TvEnd("chevron-right", focused)
                }
                TvRow({ m.connectAtStart(!m.atStart) }, Modifier.testTag("tv-start"), Role.Switch) {
                    LucideIcon("tv", size = 24.dp)
                    TvName(tr("Connect When the TV Starts"))
                    val said = if (m.atStart) tr("On") else tr("Off")
                    Box(Modifier.semantics { stateDescription = said }) { TvSwitch(m.atStart) }
                }
            }
            TvGroup(null, Modifier.padding(top = 16.dp)) {
                TvRow({ m.add() }, Modifier.testTag("tv-add")) { LucideIcon("plus", size = 24.dp); TvName(tr("Add from Phone or Computer")) }
                if (manage != null) TvRow(manage, Modifier.testTag("tv-manage")) { focused -> LucideIcon("server", size = 24.dp); TvName(tr("Manage Servers")); TvEnd("chevron-right", focused) }
                if (update != null) TvUpdateRow(update, Modifier)
                if (licences != null) TvRow(licences, Modifier.testTag("tv-licences")) { focused -> LucideIcon("file-text", size = 24.dp); TvName(tr("Licences")); TvEnd("chevron-right", focused) }
            }
        }
    }
}

/** The licences on a TV that has no settings yet: a page of their own, read with the arrows, left with Back. */
@Composable
private fun TvLicences(close: () -> Unit) = ForRemote {
    BackPress { close() }
    Box(Modifier.fillMaxSize().padding(REMOTE_EDGES), contentAlignment = Alignment.TopCenter) {
        Column(Modifier.widthIn(max = 600.dp).fillMaxWidth()) {
            Text(tr("Licences"), Modifier.padding(start = 12.dp, bottom = 8.dp), fontSize = 24.sp, lineHeight = 30.sp, fontWeight = FontWeight.Bold)
            RemoteScroll(true, Modifier.weight(1f).fillMaxWidth().testTag("tv-licences-page")) { LicencesContent() }
        }
    }
}

/** A newer version is out: OK updates, and while it's busy, stops that. */
@Composable
private fun TvUpdateRow(u: TvUpdate, modifier: Modifier) {
    val v = u.version ?: return
    val now = u.updating
    TvRow({ u.press() }, modifier.testTag("tv-update")) {
        LucideIcon("arrow-up", size = 24.dp)
        Column(Modifier.weight(1f)) {
            Text(
                when (now) {
                    is Updating.Downloading -> tr("Downloading VPN Sync %@…", now.version)
                    is Updating.Checking -> tr("Checking the download…")
                    is Updating.Installing -> tr("Installing VPN Sync %@…", now.version)
                    else -> tr("VPN Sync %@ is out", v)
                }, fontSize = 19.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            val small = if (now?.busy == true) (now as? Updating.Downloading)?.let { d -> d.total?.takeIf { it > 0 }?.let { "${d.done * 100 / it}%" } } else u.note(v)
            if (small != null) Text(small, fontSize = 15.sp, lineHeight = 19.sp, color = LocalContentColor.current.copy(alpha = 0.7f))
        }
        Text(if (now?.busy == true) tr("Cancel") else tr("Update"), fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
    }
}

/** The type the TV is to use for [e] isn't there, or can't be read: nothing connects until one is chosen. */
private fun lost(m: TvModel, e: TvEntry): Boolean = m.use(e).let { it == null || it !in m.has(e) }

/** The chosen one, where it is another device name on [e]'s server and not on WireGuard. */
private fun heldBy(m: TvModel, e: TvEntry): TvEntry? = m.chosen?.takeIf { it != e && it.server == e.server && m.use(it) != LinkType.WireGuard }

/** What is said of a profile that has just come. */
private fun arrived(m: TvModel, a: TvModel.Adding.Got): String {
    val elsewhere = m.on && m.chosen != a.entry
    val stays = tr("The TV stays connected to %@ until you change it.", m.chosen?.server ?: "")
    // (connecting as it would be refused: so it isn't called ready)
    if (lost(m, a.entry)) {
        val use = m.use(a.entry)
        val server = a.entry.server
        return when {
            !elsewhere && use != null -> tr("This TV was set to %@ for %@, which isn't there any more. The TV is not connected now. Choose a type under Connect with.", use.shown, server)
            !elsewhere -> tr("This version of VPN Sync can't read which type was chosen for %@. The TV is not connected now. Choose a type under Connect with.", server)
            use != null -> sentences(stays, tr("This TV was set to %@ for %@, which isn't there any more. To connect to it, choose it under Connect through, then a type under Connect with.", use.shown, server))
            else -> sentences(stays, tr("This version of VPN Sync can't read which type was chosen for %@. To connect to it, choose it under Connect through, then a type under Connect with.", server))
        }
    }
    // (another device name on the same server doesn't take over from a chosen type: TvModel.keep)
    val held = heldBy(m, a.entry)
    if (held != null) {
        val type = m.use(held)
        return if (type != null) tr("This TV is still set to connect as %@, with %@. To use %@, choose it under Connect through.", held.device, type.shown, a.entry.device)
            else tr("This TV is still set to connect as %@. To use %@, choose it under Connect through.", held.device, a.entry.device)
    }
    val how = if (elsewhere) stays
        else when (m.link) { TvLink.Connected -> tr("It's connected as %@.", a.entry.device); TvLink.Off -> tr("Ready to connect as %@.", a.entry.device); else -> tr("Connecting…") }
    // (another type than the TV's choice for it was sent: that doesn't switch by itself)
    val sent = a.sent
    val use = m.use(a.entry)
    return if (sent == null || use == null || use == sent) how else sentences(how, tr("It is still set to %@. To use %@, choose it under Connect with.", use.shown, sent.shown))
}

private fun sentence(m: TvModel, chosen: TvEntry): String = (m.detail ?: usual(m, chosen)).let {
    // (over for good, with nothing getting out: there is only Disconnect here, so that comes first)
    if (m.stats?.over == null) it else sentences(it, tr("Until you disconnect, this TV has no internet."))
}

private fun usual(m: TvModel, chosen: TvEntry): String = when (m.note) {
    TvNote.NotAllowed -> tr("Android didn't let VPN Sync connect. Press Connect and say yes to its question.")
    TvNote.NoName -> tr("The server's name wasn't found. Is the TV online?")
    TvNote.TakenOver -> tr("Another VPN app took over, or Android ended the connection.")
    TvNote.NotReadable -> tr("This profile can't be read any more. Send it to the TV again.")
    TvNote.Failed -> tr("The connection couldn't be started. Try again.")
    TvNote.TypeGone -> m.use(chosen).let { type ->
        if (type == null) tr("This version of VPN Sync can't read which type was chosen for %@. Choose one to connect.", chosen.server)
        else tr("%@ isn't set up for %@ on %@ any more. Choose another type to connect.", type.shown, chosen.device, chosen.server)
    }
    null -> when (m.link) {
        TvLink.Off -> tr("This TV uses the internet without %@.", chosen.server)
        TvLink.Connecting -> tr("Asking %@…", chosen.server)
        TvLink.Connected -> tr("Everything on this TV goes through %@.", chosen.server)
        TvLink.NoAnswer -> tr("%@ isn't answering. Until it does, or you disconnect, this TV has no internet.", chosen.server)
    }
}

@Composable
private fun Amount(icon: String, tint: Color, bytes: Long) = Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
    LucideIcon(icon, size = 18.dp, tint = tint)
    Text(formatBytes(bytes), fontSize = 17.sp, color = palette.secondary)
}

@Composable
private fun Uptime(m: TvModel) {
    val since = m.since ?: return
    var now by remember { mutableStateOf(System.currentTimeMillis()) }
    LaunchedEffect(since) { while (true) { now = System.currentTimeMillis(); delay(1000) } }
    val s = ((now - since) / 1000).coerceAtLeast(0)
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        LucideIcon("clock", size = 18.dp, tint = palette.secondary)
        Text(formatLasted(s), fontSize = 17.sp, color = palette.secondary)
    }
}

@Composable
private fun TvRemove(e: TvEntry, yes: () -> Unit, no: () -> Unit) {
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center) {
        Text(tr("Remove %@ from this TV?", e.server), fontSize = 36.sp, fontWeight = FontWeight.Bold)
        Text(tr("The TV forgets the profile of %@. The device stays on the server: remove it there too if this TV is leaving the house.", e.device),
            Modifier.padding(top = 10.dp, bottom = 28.dp).width(640.dp), fontSize = 19.sp, lineHeight = 26.sp, color = palette.secondary)
        Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            TvButton(tr("Cancel"), null, no, Modifier.focusRequester(first()).testTag("tv-remove-no"), size = 20)
            TvPress(yes, Modifier.testTag("tv-remove-yes"), fill = palette.dangerFill, ink = Color.White) { Text(tr("Remove"), fontSize = 20.sp, fontWeight = FontWeight.SemiBold) }
        }
    }
}

/** Which of the types kept for [e] it connects with; the focus starts on the one it is. */
@Composable
private fun TvTypes(m: TvModel, e: TvEntry, close: () -> Unit) {
    val has = LinkType.entries.filter { it in m.has(e) }
    val use = m.use(e)
    val start = first()
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        Text(tr("Connect with"), fontSize = 36.sp, fontWeight = FontWeight.Bold)
        Text(e.server, Modifier.padding(top = 8.dp), fontSize = 19.sp, color = palette.secondary)
        // (with many types the list is taller than the screen: it scrolls, and Cancel stays where it can be seen)
        TvGroup(null, Modifier.padding(top = 24.dp).width(640.dp).weight(1f, fill = false)) {
            val scroll = rememberScrollState()
            Column(Modifier.weight(1f, fill = false).fades({ scroll.canScrollBackward }, { scroll.canScrollForward }).verticalScroll(scroll)) {
                for (type in has) TvRow(
                    { m.useType(e, type); close() },
                    Modifier.then(if (type == (use.takeIf { it in has } ?: has.firstOrNull())) Modifier.focusRequester(start) else Modifier)
                        .semantics { selected = type == use }.testTag("tv-type-${type.id}"),
                    Role.RadioButton,
                ) { focused ->
                    if (type == use) LucideIcon("circle-check", size = 24.dp, tint = if (focused) LocalContentColor.current else palette.online)
                    else Box(Modifier.padding(2.dp).size(20.dp).border(2.dp, LocalContentColor.current.copy(alpha = 0.4f), CircleShape))
                    Column(Modifier.weight(1f)) {
                        Text(type.shown, fontSize = 19.sp, fontWeight = FontWeight.SemiBold)
                        Text(typeAbout(type), fontSize = 15.sp, lineHeight = 19.sp, color = LocalContentColor.current.copy(alpha = 0.7f))
                    }
                }
            }
        }
        TvButton(tr("Cancel"), null, close, Modifier.padding(top = 24.dp).then(if (has.isEmpty()) Modifier.focusRequester(start) else Modifier).testTag("tv-type-cancel"), size = 20)
    }
}

@Composable
private fun TvAdd(m: TvModel, a: TvModel.Adding) {
    when (a) {
        is TvModel.Adding.Waiting -> Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(48.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1.3f)) {
                Text(tr("Send to this TV"), fontSize = 34.sp, fontWeight = FontWeight.Bold)
                Step(1, tr("Use a phone or computer with VPN Sync, on the same network as this TV."))
                Step(2, tr("Scan the code, or choose Send to TV for a device there. To manage servers here: Send Servers to TV, in its Settings."))
                Step(3, tr("Asked for the address and the code? Type these:"))
                Column(Modifier.padding(start = 46.dp, top = 12.dp)) {
                    Text(a.at.at, Modifier.testTag("tv-at"), fontSize = 26.sp, fontFamily = FontFamily.Monospace)
                    Text(TvCode.shown(a.at.code), Modifier.testTag("tv-code"), fontSize = 34.sp, fontWeight = FontWeight.Bold, fontFamily = FontFamily.Monospace, color = palette.accentInk)
                }
                TvButton(tr("Cancel"), null, { m.stopAdding() }, Modifier.padding(top = 26.dp).focusRequester(first()).testTag("tv-cancel"))
            }
            Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
                QRImage(a.at.link, maxWidth = 330.dp)
                Text(tr("Good for 10 minutes, and once."), Modifier.padding(top = 14.dp), fontSize = 15.sp, color = palette.secondary)
            }
        }
        is TvModel.Adding.Got -> Message("circle-check", palette.online, tr("%@ is on this TV", a.entry.server), arrived(m, a)) {
            // (held: no Connect here, since it would be read as connecting as the one that came)
            if (lost(m, a.entry) || heldBy(m, a.entry) != null) TvButton(tr("Done"), null, { m.stopAdding() }, Modifier.focusRequester(first()).testTag("tv-done"), main = true, size = 22)
            else if (m.on && m.chosen != a.entry) Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                TvButton(tr("Done"), null, { m.stopAdding() }, Modifier.focusRequester(first()).testTag("tv-done"), size = 22)
                TvButton(tr("Connect"), "power", { m.stopAdding(); m.choose(a.entry); if (!m.on) m.connect() }, Modifier.testTag("tv-connect-now"), main = true, size = 22)
            }
            else if (m.on) TvButton(tr("Done"), null, { m.stopAdding() }, Modifier.focusRequester(first()).testTag("tv-done"), main = true, size = 22)
            else TvButton(tr("Connect"), "power", { m.stopAdding(); m.connect() }, Modifier.focusRequester(first()).testTag("tv-connect-now"), main = true, size = 22)
        }
        TvModel.Adding.Over -> Message("clock", palette.warning, tr("This code is used up"), tr("A code is good for 10 minutes and a few tries.")) {
            TvButton(tr("New Code"), "refresh-cw", { m.add() }, Modifier.focusRequester(first()).testTag("tv-again"), main = true, size = 22)
        }
        TvModel.Adding.OtherVpn -> Message("shield-alert", palette.warning, tr("Another VPN app is on"), tr("While it's on, Android lets nothing from your network through to VPN Sync. Turn it off in that app, then try again.")) {
            TvButton(tr("Try Again"), "refresh-cw", { m.add() }, Modifier.focusRequester(first()).testTag("tv-again"), main = true, size = 22)
        }
        TvModel.Adding.NoNetwork -> Message("wifi-off", palette.warning, tr("This TV isn't on a home network"), tr("Connect it to Wi-Fi or a cable first.")) {
            TvButton(tr("Try Again"), "refresh-cw", { m.add() }, Modifier.focusRequester(first()).testTag("tv-again"), main = true, size = 22)
        }
    }
}

@Composable
private fun Step(n: Int, text: String) = Row(Modifier.padding(top = 18.dp), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
    Box(Modifier.size(32.dp).clip(CircleShape).background(palette.accent), contentAlignment = Alignment.Center) { Text("$n", color = Color.White, fontSize = 17.sp, fontWeight = FontWeight.Bold) }
    Text(text, Modifier.weight(1f).padding(top = 2.dp), fontSize = 20.sp, lineHeight = 27.sp)
}

@Composable
internal fun Message(icon: String, tint: Color, title: String, text: String, button: @Composable () -> Unit) {
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
        LucideIcon(icon, size = 72.dp, tint = tint)
        Text(title, Modifier.padding(top = 20.dp), fontSize = 36.sp, fontWeight = FontWeight.Bold)
        Text(text, Modifier.padding(top = 10.dp, bottom = 28.dp).widthIn(max = 640.dp), fontSize = 19.sp, lineHeight = 27.sp, textAlign = TextAlign.Center, color = palette.secondary)
        button()
    }
}
