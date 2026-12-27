package local.vpnsync.ui.server

// Reach Home, from the Server care card (app/HomeSheet.swift): files, a printer or a camera at home, through the VPN.
// Something at home that's always on calls the server; this sets that up, and says what's shared and with whom. A
// phone shows a list with Open and Share; a wide window the route there and a switch for each thing.

import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.devices.openQR
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.io.File
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import local.vpnsync.model.ServerHome
import local.vpnsync.model.joinNames
import local.vpnsync.store.ServerCare
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.launchCareWork
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LocalSheet
import local.vpnsync.ui.LocalWide
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Menu
import local.vpnsync.ui.SheetAction
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.Switch
import local.vpnsync.ui.devices.ProgressRow
import local.vpnsync.ui.devices.RowPadding
import local.vpnsync.ui.mainButtonColors
import local.vpnsync.ui.palette

/** What the sheet holds: what's chosen for setting up, the command or settings (they have home's key), and the work. */
internal class HomeModel(val sheets: Sheets, val store: Store, val server: String, val care: ServerCare, val live: ServerLive?) {
    var way by mutableStateOf(ServerHome.Way.linux)
    var network by mutableStateOf("")
    var code by mutableStateOf<String?>(null)

    val desktop: Boolean get() = store.platform.os != "android"

    /** The command or settings aren't kept once the sheet is gone. */
    fun clear() { code = null }

    fun load() {
        if (network.isEmpty()) network = (if (store.demo) "192.168.1.0/24" else ServerHome.ownNetwork()) ?: ""
        store.launchCareWork {
            care.loadHome(server, store)
            care.home?.way?.let { way = it }
            fetchCode()
        }
    }

    /** A home that's set up and not connected yet: what goes there, asked for again. */
    suspend fun fetchCode() {
        val h = care.home ?: return
        if (code == null && h.state == ServerHome.State.waiting && h.way != ServerHome.Way.mac) code = care.homeCode(server, store)
    }

    /** While home hasn't connected yet it's asked every few seconds; afterwards once in a while, as long as this is open. */
    suspend fun poll() {
        care.pollHome(server, store)
        if (care.home?.state != ServerHome.State.waiting) code = null
        care.home?.way?.takeIf { care.home?.state != ServerHome.State.off }?.let { way = it }
        fetchCode()
    }

    fun begin() {
        val w = way
        val n = network.trim()
        store.launchChange { care.setUpHome(w, n, server, store)?.let { code = it } }
    }

    private fun change(
        what: String, words: List<String>?, timeout: Int = 90,
        at: (ServerHome) -> ServerHome = { it }, done: (ServerHome) -> Boolean = { false },
    ) {
        store.launchChange {
            care.changeHome(what, words, server, store, timeout, at, done)
            if (care.home?.state == ServerHome.State.off) code = null
        }
    }

    fun share(t: ServerHome.Thing, on: Boolean) = change(
        t.address, ServerHome.shareWords(t.address, on), at = { it.with(t.address, on) },
        done = { h -> h.things.any { it.address == t.address && it.on == on } },
    )

    fun rename(t: ServerHome.Thing, name: String) = change(
        t.address, ServerHome.shareWords(t.address, t.on, name), done = { h -> h.things.any { it.address == t.address && it.name == name } },
    )

    fun scan() = change("scan", listOf("scan"), timeout = 180)

    /** vpn-home refuses the lot for one name it doesn't know any more: those are left out, once what there is has been read. */
    fun setWho(who: List<String>) {
        val devices = live?.devices?.map { it.name }.orEmpty()
        val people = live?.usage?.people?.map { it.name }
        val kept = if (devices.isEmpty() || people == null) who else who.filter { if (it.startsWith("@")) it.drop(1) in people else it in devices }
        change("who", ServerHome.whoWords(kept), at = { it.copy(who = kept) }, done = { it.who.toSet() == kept.toSet() })
    }

    fun off() = change("off", listOf("off"), done = { it.state == ServerHome.State.off })

    fun offAsks() {
        sheets.confirm(
            tr("Turn off Reach Home?"),
            tr("Nothing at home can be reached any more, and %@ forgets its keys. To use it again you set it up again at home.", server),
            confirm = tr("Turn Off"),
        ) { off() }
    }

    fun askName(t: ServerHome.Thing) {
        val text = mutableStateOf(t.name)
        sheets.show(tr("Name"), dismissLabel = tr("Cancel"), action = SheetAction(tr("Save"), enabled = { ServerHome.name(text.value) != null }) {
            ServerHome.name(text.value)?.let { n -> sheets.close(); rename(t, n) }
        }) {
            Text(tr("Devices reach it by this name with .home after it."), fontSize = 14.sp, color = secondaryColor)
            OutlinedTextField(
                text.value, { text.value = it.take(40) }, singleLine = true, modifier = Modifier.fillMaxWidth().padding(top = 12.dp).testTag("home-name"),
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
            )
            ServerHome.name(text.value)?.let { Text("$it.home", fontSize = 13.sp, color = secondaryColor, modifier = Modifier.padding(top = 8.dp, start = 4.dp)) }
        }
    }

    fun open(t: ServerHome.Thing) {
        val url = t.url ?: return
        if (!store.platform.openIfAble(url)) {
            store.platform.copy(url)
            store.show(tr("Nothing on this device opens %@, so it was copied.", url))
        }
    }

    fun copy(text: String) { store.platform.copy(text); store.show(tr("Copied")) }

    /** The command and the settings hold home's key: marked so on the clipboard. */
    fun copyCode() { code?.let { store.platform.copy(it, sensitive = true); store.show(tr("Copied")) } }

    private val fileName = "vpn-sync-home.conf"

    fun saveFile() {
        val text = code ?: return
        store.launchCareWork {
            try {
                if (store.platform.saveSecret(fileName, (text + "\n").toByteArray())) store.show(tr("Saved %@", fileName))
            } catch (e: CancellationException) { throw e } catch (_: Exception) { store.show(tr("The file couldn't be saved there.")) }
        }
    }

    fun shareFile() {
        val text = code ?: return
        store.launchCareWork {
            // (where the profiles are: a folder only this app reads. This file goes right after. The copy Android shares
            // from stays for the app that reads it, until the next share, or until this app is left or returned to ten
            // minutes or more later)
            val f = File(store.profilesDir.apply { mkdirs() }, fileName)
            f.writeText(text + "\n")
            runCatching { Files.setPosixFilePermissions(f.toPath(), PosixFilePermissions.fromString("rw-------")) }
            try { store.platform.share(listOf(f)) } finally { f.delete() }
        }
    }
}

internal fun openHome(sheets: Sheets, store: Store, server: String, care: ServerCare, live: ServerLive?) {
    care.forgetSaid()
    val m = HomeModel(sheets, store, server, care, live)
    sheets.show(tr("Reach Home"), onClose = { m.clear() }) { HomeContent(m) }
}

@Composable
internal fun HomeContent(m: HomeModel) {
    val care = m.care
    val h = care.home
    LaunchedEffect(Unit) { m.load() }
    // while it waits (also for a Mac to be set up elsewhere) every 5 seconds, afterwards every 30
    val soon = h != null && (h.state == ServerHome.State.waiting || h.state == ServerHome.State.off && m.way == ServerHome.Way.mac)
    val watching = soon || h != null && h.state != ServerHome.State.off
    LaunchedEffect(watching, soon) {
        while (watching) {
            delay(if (soon) 5_000 else 30_000)
            if (!m.store.inBackground && !m.store.locked) m.poll()
        }
    }
    // (nothing is made until the command or the file is asked for: until then leaving it is cancelling)
    val sheet = LocalSheet.current
    val leave = if (h?.state == ServerHome.State.off) tr("Cancel") else tr("Done")
    // (a phone's page of a connected home has its own large heading, so the bar has none)
    val bar = if (!LocalWide.current && (h?.state == ServerHome.State.on || h?.state == ServerHome.State.lost)) "" else tr("Reach Home")
    LaunchedEffect(leave, bar) { sheet?.dismissLabel = leave; sheet?.title = bar }
    Column(Modifier.fillMaxWidth().padding(top = 2.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        when {
            h == null -> Asking(m)
            h.state == ServerHome.State.off || h.state == ServerHome.State.waiting -> SetUpHome(m, h)
            else -> Connected(m, h)
        }
        // what became of its port in the provider's firewall
        care.homeSaid?.let { Box(Modifier.padding(horizontal = 6.dp)) { Footnote(it) } }
    }
}

@Composable
private fun Asking(m: HomeModel) {
    val note = m.care.homeNote
    Card(padding = 0.dp) {
        if (note == null) ProgressRow(tr("Asking %@…", m.server))
        else Column(RowPadding.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(note, fontSize = 14.sp, textAlign = TextAlign.Center, color = if (m.care.homeNeedsTools) secondaryColor else palette.danger)
            if (m.care.homeNeedsTools) SmallButton(tr("Set Up…")) { m.sheets.close(); openSetUp(m.sheets, m.store, m.server, toolsOnly = true) }
            else SmallButton(tr("Try Again")) { m.load() }
        }
    }
}

// MARK: connected

@Composable
private fun Connected(m: HomeModel, h: ServerHome) {
    val wide = LocalWide.current
    val on = h.state == ServerHome.State.on
    if (wide) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(tr("Through %@", m.server), fontSize = 14.sp, color = secondaryColor, modifier = Modifier.weight(1f))
            StatePill(h)
        }
        RouteCard(m.server, h)
    } else {
        Column(Modifier.padding(horizontal = 4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(tr("Home"), fontSize = 28.sp, lineHeight = 32.sp, fontWeight = FontWeight.Bold)
            Text(if (on) tr("Connected through %@", m.server) else tr("Through %@", m.server), fontSize = 15.sp, color = secondaryColor)
        }
    }
    h.problemText(m.server)?.let { Warning(it) }
    Found(m, h, wide)
    Who(m, h, wide)
    if (!wide && on) {
        Card(radius = CardRadius, padding = 14.dp) {
            Row(Modifier.semantics(mergeDescendants = true) {}, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                IconTile("house", tint = palette.online, fill = palette.online.copy(alpha = 0.18f))
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Title(tr("%@ is on", h.homeName))
                    Detail(
                        if (m.care.alerts?.isOn == true) tr("It keeps your home connected. You get an alert if it drops out.")
                        else tr("It keeps your home connected. Turn on Server alerts to hear when it drops out."),
                    )
                }
            }
        }
    }
    m.care.homeFailed?.let { Warning(it) }
    Column(Modifier.padding(horizontal = 6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Footnote(
            if (m.desktop) tr("The names work while this computer is on the VPN.") else tr("The names work while this device is on the VPN."),
        )
        if (!m.desktop) Footnote(tr("With Private DNS set to a fixed provider, Android doesn't find the .home names. The address still works: choose Copy Address."))
    }
    val idle = m.care.homeBusy == null
    if (wide) {
        Row(Modifier.fillMaxWidth().padding(start = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(tr("Nothing at home is opened to the internet."), fontSize = 12.sp, color = secondaryColor, modifier = Modifier.weight(1f))
            if (m.care.homeBusy == "off") Spinner()
            SmallButton(tr("Turn Off…"), enabled = idle) { m.offAsks() }
        }
    } else {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically) {
            if (m.care.homeBusy == "off") Spinner()
            SmallButton(tr("Turn Off Reach Home…"), enabled = idle) { m.offAsks() }
        }
    }
}

@Composable
private fun StatePill(h: ServerHome) {
    val good = h.state == ServerHome.State.on && h.problem == null
    val tint = if (good) palette.online else palette.warning
    Row(
        Modifier.height(28.dp).clip(CircleShape).background(tint.copy(alpha = 0.18f)).padding(horizontal = 12.dp).semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        LucideIcon(if (h.state == ServerHome.State.on) "circle-check" else "triangle-alert", size = 14.dp, tint = tint)
        Text(h.headline, fontSize = 12.5.sp, fontWeight = FontWeight.SemiBold, color = tint)
    }
}

/** Your devices, the server, home: the lines are green while home is connected. */
@Composable
private fun RouteCard(server: String, h: ServerHome) {
    val tint = if (h.state == ServerHome.State.on) palette.online else palette.warning
    Card(radius = CardRadius, padding = 14.dp) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
            Stop("smartphone", tr("Your devices"), tr("anywhere"), tint)
            RouteLine(tint, Modifier.weight(1f))
            Stop("server", server, tr("passes it on"), tint)
            RouteLine(tint, Modifier.weight(1f))
            Stop("house", tr("Home"), h.homeName, tint)
        }
    }
}

private val circle = 52.dp

@Composable
private fun RouteLine(tint: Color, modifier: Modifier) {
    Box(modifier.padding(top = circle / 2 - 1.5.dp).height(3.dp).background(tint))
}

@Composable
private fun Stop(icon: String, title: String, detail: String, tint: Color) {
    Column(
        Modifier.width(112.dp).semantics(mergeDescendants = true) {},
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        Box(Modifier.size(circle).clip(CircleShape).background(palette.pill).border(2.dp, tint, CircleShape), contentAlignment = Alignment.Center) {
            LucideIcon(icon, size = 23.dp)
        }
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(title, fontSize = 13.sp, lineHeight = 17.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(detail, fontSize = 12.sp, lineHeight = 16.sp, color = secondaryColor, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun Found(m: HomeModel, h: ServerHome, wide: Boolean) {
    val busy = m.care.homeBusy
    Card(radius = CardRadius, padding = 0.dp) {
        Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(tr("Found at home"), fontSize = 14.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
            if (busy == "scan") Box(Modifier.padding(end = 10.dp)) { Spinner() }
            LinkButton(tr("Look Again"), enabled = busy == null && h.state == ServerHome.State.on) { m.scan() }
        }
        if (h.things.isEmpty()) {
            Text(
                tr("Nothing found yet. Files, printers and cameras show up here when they're on."),
                fontSize = 13.sp, lineHeight = 17.sp, color = secondaryColor, modifier = Modifier.padding(start = 16.dp, end = 16.dp, bottom = 16.dp),
            )
        }
        for (t in h.things) {
            HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
            if (wide) WideRow(m, t) else PhoneRow(m, t)
        }
    }
}

/** On a wide window: the name, its address, the rest behind ⋯, and a switch. */
@Composable
private fun WideRow(m: HomeModel, t: ServerHome.Thing) {
    val idle = m.care.homeBusy == null
    Row(
        Modifier.fillMaxWidth().padding(start = 16.dp, end = 14.dp, top = 11.dp, bottom = 11.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        IconTile(t.kind.icon, label = t.kind.title)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Title(t.label)
            Detail(if (t.on) t.domain else t.address)
        }
        if (m.care.homeBusy == t.address) Spinner()
        More(m, t, "ellipsis", phone = false)
        val says = tr("%@, %@, can be reached", t.kind.title, t.name)
        Box(Modifier.height(32.dp), contentAlignment = Alignment.Center) {
            Switch(
                t.on, { m.share(t, it) }, enabled = idle,
                modifier = Modifier.wrapContentHeight(unbounded = true).testTag("home-share-${t.address}").semantics { contentDescription = says },
            )
        }
    }
}

/** On a phone: Open (or a tick when an app has to do it) for what's shared, Share for what isn't. */
@Composable
private fun PhoneRow(m: HomeModel, t: ServerHome.Thing) {
    val idle = m.care.homeBusy == null
    Row(
        Modifier.fillMaxWidth().padding(start = 14.dp, end = 4.dp, top = 11.dp, bottom = 11.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        IconTile(t.kind.icon, label = t.kind.title)
        Column(Modifier.weight(1f).padding(start = 2.dp), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Title(t.label, 16)
            Detail(if (t.on) t.domain else tr("Not shared"))
        }
        when {
            m.care.homeBusy == t.address -> Box(Modifier.width(44.dp), contentAlignment = Alignment.Center) { Spinner() }
            !t.on -> RowButton(tr("Share"), idle, "home-share-${t.address}") { m.share(t, true) }
            t.url != null && !m.store.platform.tv -> RowButton(tr("Open"), true, "home-open-${t.address}") { m.open(t) }
            else -> Box(Modifier.width(44.dp), contentAlignment = Alignment.Center) {
                LucideIcon("circle-check", size = 22.dp, tint = palette.online, label = tr("Shared"))
            }
        }
        More(m, t, "ellipsis-vertical", phone = true)
    }
}

/** Open, copy, rename, and on a phone stop sharing. */
@Composable
private fun More(m: HomeModel, t: ServerHome.Thing, icon: String, phone: Boolean) {
    val sheets = LocalSheets.current
    var open by remember { mutableStateOf(false) }
    val idle = m.care.homeBusy == null
    Box {
        IconButton({ open = true }, enabled = idle, modifier = Modifier.size(width = 36.dp, height = 40.dp).testTag("home-more-${t.address}")) {
            LucideIcon(icon, size = 18.dp, tint = secondaryColor, label = tr("More for %@", t.name))
        }
        Menu(open, { open = false }) {
            @Composable fun item(label: String, symbol: String, run: () -> Unit) =
                DropdownMenuItem({ Text(label) }, { open = false; run() }, leadingIcon = { LucideIcon(symbol, size = 18.dp) })
            if (t.on && m.store.platform.tv) item(tr("Show QR Code"), "qr-code") { openQR(sheets, t.label, t.url ?: t.domain, tr("Scan with a phone that's on this VPN"), t.domain + "\n" + t.here) }
            else if (t.on) {
                if (t.url != null) item(tr("Open"), "external-link") { m.open(t) }
                item(tr("Copy Name"), "copy") { m.copy(t.domain) }
                item(tr("Copy Address"), "network") { m.copy(t.here) }
            }
            item(tr("Rename…"), "pencil") { m.askName(t) }
            if (phone && t.on) item(tr("Stop Sharing"), "x") { m.share(t, false) }
        }
    }
}

/** Who can reach what's shared: the people with devices here, and the devices that are nobody's. */
@Composable
private fun Who(m: HomeModel, h: ServerHome, wide: Boolean) {
    val live = m.live
    val usage = live?.usage
    val devices = (live?.devices?.map { it.name }?.ifEmpty { null } ?: live?.allDevices?.map { it.name } ?: emptyList()).filter { ServerHome.isDevice(it) }
    val people = usage?.people?.map { it.name } ?: emptyList()
    val nobodys = devices.filter { usage?.person?.get(it) == null }
    val count = h.devices(devices) { usage?.person?.get(it) }.size
    val names = h.who.map { if (it.startsWith("@")) it.drop(1) else live?.title(it) ?: it }
    val chosen = when {
        names.isEmpty() -> tr("Choose")
        names.size > 2 -> tr("%@ and %lld more", names[0], names.size - 1)
        else -> joinNames(names)
    }

    @Composable fun words() {
        Title(tr("Who can reach them"), if (wide) 14 else 16)
        // (before the devices are read, nothing is said about their number)
        if (usage != null) Text(h.whoText(count), fontSize = 13.sp, lineHeight = 17.sp, color = if (count == 0) palette.warning else secondaryColor)
    }

    @Composable fun picker() {
        var open by remember { mutableStateOf(false) }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (m.care.homeBusy == "who" && wide) Spinner()
            Box {
                FilledTonalButton(
                    { open = true }, enabled = m.care.homeBusy == null, contentPadding = PaddingValues(start = 14.dp, end = 10.dp),
                    colors = ButtonDefaults.filledTonalButtonColors(containerColor = palette.pill, contentColor = palette.accentInk),
                    border = BorderStroke(1.dp, palette.rim), modifier = Modifier.height(34.dp).testTag("home-who"),
                ) {
                    Text(chosen, fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 180.dp))
                    Box(Modifier.size(6.dp))
                    LucideIcon("chevron.down", size = 14.dp)
                }
                Menu(open, { open = false }) {
                    @Composable fun pick(key: String, title: String) = DropdownMenuItem(
                        { Text(title) },
                        { open = false; m.setWho(if (key in h.who) h.who - key else h.who + key) },
                        trailingIcon = if (key in h.who) { { LucideIcon("check", size = 16.dp, label = tr("On")) } } else null,
                        modifier = Modifier.testTag("home-who-$key"),
                    )
                    @Composable fun section(title: String) =
                        Text(title, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = secondaryColor, modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp))
                    // (and whoever was chosen and isn't among them any more, so that it can be taken away)
                    val persons = (people + h.who.filter { it.startsWith("@") }.map { it.drop(1) }).distinct()
                    val others = (nobodys + h.who.filterNot { it.startsWith("@") }).distinct()
                    if (persons.isNotEmpty()) { section(tr("People")); for (p in persons) pick("@$p", p) }
                    if (others.isNotEmpty()) { section(tr("Devices")); for (d in others) pick(d, live?.title(d) ?: d) }
                }
            }
            if (m.care.homeBusy == "who" && !wide) Spinner()
        }
    }

    Card(radius = CardRadius, padding = 0.dp) {
        if (wide) Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 13.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) { words() }
            picker()
        } else Row(Modifier.fillMaxWidth().padding(14.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            IconTile("user")
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                words()
                Box(Modifier.padding(top = 8.dp)) { picker() }
            }
        }
    }
}

// MARK: setting up

@Composable
private fun SetUpHome(m: HomeModel, h: ServerHome) {
    val wide = LocalWide.current
    val waiting = h.state == ServerHome.State.waiting
    val idle = m.care.homeBusy == null
    Column(Modifier.padding(horizontal = 4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        if (!wide) Text(tr("Your files, printer and cameras, from anywhere"), fontSize = 15.sp, color = secondaryColor)
        Text(tr("Pick something at home that is always on"), fontSize = if (wide) 14.sp else 17.sp, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(top = if (wide) 0.dp else 8.dp))
    }
    fun pickable(w: ServerHome.Way) = idle && (!waiting || w == m.way)
    if (wide) {
        Row(Modifier.fillMaxWidth().height(IntrinsicSize.Max).selectableGroup(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            for (w in ServerHome.Way.entries) WayCard(w, m.way == w, pickable(w), Modifier.weight(1f).fillMaxHeight()) { m.way = w }
        }
    } else {
        Card(radius = CardRadius, padding = 0.dp) {
            Column(Modifier.selectableGroup()) {
                for (w in ServerHome.Way.entries) {
                    if (w != ServerHome.Way.entries.first()) HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
                    WayRow(w, m.way == w, pickable(w)) { m.way = w }
                }
            }
        }
    }
    Step(m, waiting)
    m.care.homeFailed?.let { Warning(it) }
    Row(Modifier.padding(horizontal = 6.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        LucideIcon("shield-check", size = 16.dp, tint = secondaryColor, modifier = Modifier.padding(top = 1.dp))
        Text(tr("Home calls %@, not the other way round. Your router stays as it is, with no port opened.", m.server), fontSize = 12.sp, lineHeight = 17.sp, color = secondaryColor)
    }
    val begin = when (m.way) {
        ServerHome.Way.linux -> tr("Get the Command")
        ServerHome.Way.router -> tr("Get the File")
        ServerHome.Way.mac -> null          // (it's done on that Mac)
    }
    val ready = idle && (m.way != ServerHome.Way.router || ServerHome.isNetwork(m.network.trim()))
    if (waiting) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp, if (wide) Alignment.End else Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically) {
            if (!idle) Spinner()
            SmallButton(tr("Start Over"), enabled = idle) { m.off() }
        }
    } else if (begin != null) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.End), verticalAlignment = Alignment.CenterVertically) {
            if (!idle) Spinner()
            if (wide) SmallButton(begin, enabled = ready, prominent = true) { m.begin() }
            else Button({ m.begin() }, enabled = ready, colors = mainButtonColors(), modifier = Modifier.weight(1f).heightIn(min = 48.dp)) {
                Text(begin, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
            }
        }
    }
}

/** What to do for the way chosen, and once it's asked for the command or file, and the waiting. */
@Composable
private fun Step(m: HomeModel, waiting: Boolean) {
    val mac = m.way == ServerHome.Way.mac
    Card(radius = CardRadius, padding = 0.dp) {
        Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            val title = when (m.way) {
                ServerHome.Way.linux -> if (waiting) tr("Run this on it once") else tr("One command, once")
                ServerHome.Way.router -> if (waiting) tr("Load these settings into it") else tr("A file for your router")
                ServerHome.Way.mac -> tr("Set it up on that Mac")
            }
            Title(title, 14)
            when (m.way) {
                ServerHome.Way.linux -> if (!waiting) {
                    Explain(tr("You get a command to paste into the terminal of the Raspberry Pi or Linux computer. It does the rest."))
                    if (m.store.platform.os == "linux") Explain(tr("If this computer stays at home and on, it can be the one: run the command here, in a terminal."))
                }
                ServerHome.Way.router -> if (!waiting) {
                    Explain(tr("Many routers can use WireGuard, such as GL.iNet, ASUS and OpenWrt ones. You get a file to import there."))
                    NetworkField(m)
                    Footnote(tr("Your router's settings show it."))
                }
                ServerHome.Way.mac -> Explain(
                    if (waiting) tr("It was started from a Mac. Finish it there, or start over here.")
                    else tr("In VPN Sync on the Mac that stays at home, choose Reach Home in the Tools menu."),
                )
            }
            val code = m.code
            if (waiting && code != null && !mac) CodeBox(m, code)
            if (waiting && !mac) Explain(
                if (m.way == ServerHome.Way.linux) tr("Paste it into the terminal there. It installs WireGuard, and starts by itself after a power cut. It holds home's key, so don't post it anywhere.")
                else tr("In the router's WireGuard page, import this file. It holds home's key, so don't post it anywhere."),
            )
        }
        // (a Mac is set up elsewhere, so this waits for it before anything is made here)
        if (waiting || mac) {
            HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp).semantics(mergeDescendants = true) {},
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                IconTile("clock", tint = palette.warning, fill = palette.warning.copy(alpha = 0.16f))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Title(tr("Waiting for home to connect"), 14)
                    Detail(tr("This page goes on by itself as soon as it does."))
                }
            }
        }
    }
}

/** The command (its two ends: the middle is one long word) with Copy, or the router's file to save and share. */
@Composable
private fun CodeBox(m: HomeModel, code: String) {
    val sheets = LocalSheets.current
    val tv = m.store.platform.tv
    val linux = m.way == ServerHome.Way.linux
    // (of the router's settings only how they begin: the file has all of them)
    val shown = if (!linux) code.split("\n").let { l -> if (l.size > 5) l.take(4).joinToString("\n") + "\n…" else code }
        else if (code.length > 90) code.take(48) + "…" + code.takeLast(30) else code
    val what = if (linux) tr("The command") else tr("The router's settings")
    Column(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(palette.track).padding(start = 12.dp, end = if (linux) 10.dp else 12.dp, top = 10.dp, bottom = 10.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(
                shown, fontSize = 12.sp, lineHeight = 17.sp, fontFamily = FontFamily.Monospace, maxLines = if (linux) 4 else 6,
                overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).testTag("home-code").semantics { contentDescription = what },
            )
            if (linux && !tv) SmallButton(tr("Copy"), prominent = true, icon = "copy") { m.copyCode() }
        }
        if (tv) SmallButton(tr("Show QR Code"), prominent = true, icon = "qr-code") {
            openQR(sheets, what, code, tr("Scan with a phone or computer"), tr("This code holds home's key. Don't share it."))
        }
        else if (!linux) Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            SmallButton(tr("Save the File…"), prominent = true) { m.saveFile() }
            if (!m.desktop) SmallButton(tr("Share the File…"), icon = "share-2") { m.shareFile() }
        }
    }
}

@Composable
private fun NetworkField(m: HomeModel) {
    val label = tr("Home's network")
    Row(Modifier.padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(label, fontSize = 14.sp)
        Box(
            Modifier.width(180.dp).clip(RoundedCornerShape(10.dp)).background(palette.track).border(1.dp, palette.rim, RoundedCornerShape(10.dp)).padding(horizontal = 12.dp, vertical = 9.dp),
        ) {
            BasicTextField(
                m.network, { m.network = it.take(18) }, singleLine = true, enabled = m.care.homeBusy == null,
                textStyle = TextStyle(fontSize = 15.sp, color = MaterialTheme.colorScheme.onSurface), cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false),
                modifier = Modifier.fillMaxWidth().testTag("home-network").semantics { contentDescription = label },
            )
            if (m.network.isEmpty()) Text("192.168.1.0/24", fontSize = 15.sp, color = MaterialTheme.colorScheme.outline)
        }
    }
}

@Composable
private fun WayCard(w: ServerHome.Way, on: Boolean, enabled: Boolean, modifier: Modifier, pick: () -> Unit) {
    val shape = RoundedCornerShape(14.dp)
    Column(
        modifier.alpha(if (enabled || on) 1f else 0.45f).clip(shape).background(if (on) palette.accent.copy(alpha = 0.14f) else palette.panel)
            .border(if (on) 2.dp else 1.dp, if (on) palette.accentInk else palette.rim, shape)
            .selectable(on, enabled = enabled, role = Role.RadioButton, onClick = pick).testTag("home-way-${w.name}").padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        LucideIcon(w.icon, size = 20.dp, tint = if (on) palette.accentInk else secondaryColor)
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(w.title, fontSize = 13.sp, lineHeight = 17.sp, fontWeight = FontWeight.SemiBold)
            Text(w.about, fontSize = 12.sp, lineHeight = 16.sp, color = secondaryColor)
        }
    }
}

@Composable
private fun WayRow(w: ServerHome.Way, on: Boolean, enabled: Boolean, pick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().alpha(if (enabled || on) 1f else 0.45f).background(if (on) palette.accent.copy(alpha = 0.14f) else Color.Transparent)
            .selectable(on, enabled = enabled, role = Role.RadioButton, onClick = pick).testTag("home-way-${w.name}").padding(horizontal = 14.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        IconTile(w.icon)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Title(w.title)
            Detail(w.about)
        }
        // the dot of a radio button, in the accent when chosen
        Box(Modifier.size(22.dp).border(2.dp, if (on) palette.accentInk else MaterialTheme.colorScheme.outline, CircleShape), contentAlignment = Alignment.Center) {
            if (on) Box(Modifier.size(11.dp).clip(CircleShape).background(palette.accentInk))
        }
    }
}

// MARK: small pieces

private val CardRadius = 20.dp

@Composable
private fun IconTile(icon: String, tint: Color = palette.accentInk, fill: Color = palette.track, label: String? = null) {
    Box(Modifier.size(34.dp).clip(RoundedCornerShape(10.dp)).background(fill), contentAlignment = Alignment.Center) {
        LucideIcon(icon, size = 18.dp, tint = tint, label = label)
    }
}

@Composable
private fun Title(text: String, size: Int = 15) = Text(text, fontSize = size.sp, lineHeight = (size + 4).sp, fontWeight = FontWeight.SemiBold)

@Composable
private fun Detail(text: String) = Text(text, fontSize = 13.sp, lineHeight = 17.sp, color = secondaryColor)

@Composable
private fun ColumnScope.Explain(text: String) = Text(text, fontSize = 13.sp, lineHeight = 18.sp, color = secondaryColor)

@Composable
private fun Footnote(text: String) = Text(text, fontSize = 12.sp, lineHeight = 16.sp, color = secondaryColor)

@Composable
private fun Warning(text: String) {
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(palette.warning.copy(alpha = 0.16f)).padding(horizontal = 14.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        val ink = if (palette.dark) palette.warning else Color(0xFF8A4B00)
        LucideIcon("triangle-alert", size = 16.dp, tint = ink, modifier = Modifier.padding(top = 1.dp))
        Text(text, fontSize = 13.sp, lineHeight = 18.sp, color = ink)
    }
}

/** The pill at a row's end ("Open", "Share"). */
@Composable
private fun RowButton(label: String, enabled: Boolean, tag: String, onClick: () -> Unit) {
    FilledTonalButton(
        onClick, enabled = enabled, contentPadding = PaddingValues(horizontal = 14.dp),
        colors = ButtonDefaults.filledTonalButtonColors(containerColor = palette.pill, contentColor = MaterialTheme.colorScheme.onSurface),
        border = BorderStroke(1.dp, palette.rim), modifier = Modifier.height(38.dp).testTag(tag),
    ) { Text(label, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1) }
}
