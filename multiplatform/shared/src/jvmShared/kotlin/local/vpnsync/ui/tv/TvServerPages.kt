// The servers on the TV (docs/tv-app.md): how they are, who is connected, and the everyday actions behind the PIN.
package local.vpnsync.ui.tv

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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import local.vpnsync.model.DeviceUsage
import local.vpnsync.model.ServerUpkeep
import local.vpnsync.model.ServiceAction
import local.vpnsync.model.clauseSep
import local.vpnsync.model.formatBytes
import local.vpnsync.model.formatRate
import local.vpnsync.model.portLabel
import local.vpnsync.model.sentences
import local.vpnsync.store.ServerLive
import local.vpnsync.tr
import local.vpnsync.tv.TvChange
import local.vpnsync.tv.TvPin
import local.vpnsync.tv.TvServers
import local.vpnsync.ui.BackPress
import local.vpnsync.ui.DeviceAvatar
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sparkline
import local.vpnsync.ui.StatusDot
import local.vpnsync.ui.UsageMeter
import local.vpnsync.ui.palette
import local.vpnsync.ui.relative
import local.vpnsync.ui.server.serviceStateLabel

@Composable
internal fun TvServerPages(s: TvServers, page: TvServers.Page) {
    BackPress { s.back() }
    Box(Modifier.fillMaxSize()) {
        when (page) {
            TvServers.Page.All -> All(s)
            is TvServers.Page.One -> s.store.live[page.server]?.let { One(s, page, it) } ?: LaunchedEffect(page) { s.open(null) }
            is TvServers.Page.Device -> s.store.live[page.server]?.let { Device(s, page, it) } ?: LaunchedEffect(page) { s.open(null) }
            is TvServers.Page.Ask -> if (s.pin.exists) Ask(s, page.change) else NoPin(s)
            TvServers.Page.NewPin -> NewPin(s)
            TvServers.Page.Forget -> Forget(s)
        }
        // what a change says when it's done
        s.store.toast?.let { t ->
            Text(t, Modifier.align(Alignment.BottomCenter).clip(RoundedCornerShape(16.dp)).background(Color.White).padding(horizontal = 24.dp, vertical = 14.dp)
                .semantics { liveRegion = LiveRegionMode.Polite }.testTag("tv-said"), color = FOCUS_INK, fontSize = 18.sp, fontWeight = FontWeight.Medium)
        }
    }
}

/** Something to press that has the focus again when one comes [Back][TvServers.back] to its page; the first one has it at first. */
@Composable
private fun kept(s: TvServers, page: TvServers.Page, tag: String, isFirst: Boolean): Modifier {
    // (looked at once: the focus moves on, and this must not run after it)
    val mine = remember(page) { s.focus[page]?.let { it == tag } ?: isFirst }
    return (if (mine) Modifier.focusRequester(first()) else Modifier).onFocusChanged { if (it.isFocused) s.focus[page] = tag }.testTag(tag)
}

private val FIRST_LIST = 3

@Composable
private fun All(s: TvServers) {
    val page = TvServers.Page.All
    val servers = s.store.servers
    Column(Modifier.fillMaxSize()) {
        Text(tr("Your servers"), Modifier.padding(bottom = 16.dp), fontSize = 34.sp, fontWeight = FontWeight.Bold)
        val at = remember { servers.indexOfFirst { "tv-one-${it.name}" == s.focus[page] }.coerceAtLeast(0) }
        LazyColumn(Modifier.weight(1f), rememberLazyListState((at - FIRST_LIST).coerceAtLeast(0)), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            items(servers, key = { it.name }) { c ->
                val live = s.store.live[c.name] ?: return@items
                TvPress({ s.open(TvServers.Page.One(c.name)) }, Modifier.fillMaxWidth().then(kept(s, page, "tv-one-${c.name}", c == servers.first())), grow = 1.015f) { focused ->
                    LinkDot(live)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Text(c.name, fontSize = 23.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(state(live), fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, color = LocalContentColor.current.copy(alpha = 0.75f))
                        attention(live)?.let { Text(it, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.Medium, color = if (focused) LocalContentColor.current else palette.warning) }
                    }
                    Column(horizontalAlignment = Alignment.End) {
                        Text("${live.onlineNames.size}", fontSize = 28.sp, fontWeight = FontWeight.SemiBold)
                        Text(tr("online"), fontSize = 14.sp, color = LocalContentColor.current.copy(alpha = 0.75f))
                    }
                }
            }
        }
        TvButton(tr("Remove the Servers from This TV…"), "trash-2", { s.open(TvServers.Page.Forget) }, Modifier.padding(top = 14.dp).then(kept(s, page, "tv-forget", false)))
    }
}

@Composable
private fun LinkDot(live: ServerLive) = StatusDot(when (live.link) {
    ServerLive.Link.Live -> palette.online
    is ServerLive.Link.Retrying -> palette.warning
    else -> palette.offline
}, on = live.link == ServerLive.Link.Live, size = 12.dp)

/** One line on how it is. */
private fun state(live: ServerLive): String = when (val l = live.link) {
    ServerLive.Link.Off, ServerLive.Link.Connecting -> tr("Connecting…")
    is ServerLive.Link.Retrying -> l.why
    ServerLive.Link.Live -> live.health?.let { tr("Running, CPU %lld%%, memory %lld%%, disk %lld%%", it.cpu, (it.memFraction * 100).toInt(), (it.diskFraction * 100).toInt()) } ?: tr("Running")
}

private fun attention(live: ServerLive): String? {
    val down = live.vpns.filter { live.notRunning(it.first) }.map { tr("%@ is stopped", it.second) }
    val paused = live.usage?.paused?.size ?: 0
    return (down + listOfNotNull(if (paused > 0) tr("%lld paused", paused) else null, live.upkeep?.summary) + (live.health?.warnings ?: emptyList()))
        .takeIf { it.isNotEmpty() }?.joinToString(clauseSep)
}

@Composable
private fun One(s: TvServers, page: TvServers.Page.One, live: ServerLive) {
    val name = page.server
    val x = s.extras(name)
    val busy = s.busy(name).value
    // (the live stream only counts the newer versions; what they are takes a reading)
    LaunchedEffect(live.link == ServerLive.Link.Live, live.upkeep?.summary) { if (live.link == ServerLive.Link.Live) x.loadUpkeep(name, s.store) }
    val u = ServerUpkeep.newest(live.upkeep, live.upkeepTime, x.upkeep, x.upkeepTime)
    val devices = live.allDevices
    val updates = u != null && s.canUpdate(u)
    val only = s.store.servers.size == 1
    // (what had the focus may be gone, such as Install Updates once they're installed: then the first one has it)
    remember(page) {
        val here = live.vpns.map { "tv-vpn-${it.first}" } + devices.map { "tv-device-${it.name}" } + "tv-reboot" + listOfNotNull("tv-updates".takeIf { updates }, "tv-forget".takeIf { only })
        if (s.focus[page] !in here) s.focus.remove(page)
    }
    Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(36.dp)) {
        Column(Modifier.weight(1f).fillMaxHeight()) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                LinkDot(live)
                Text(name, fontSize = 32.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Text(busy ?: state(live), Modifier.padding(top = 4.dp).testTag("tv-one-state"), fontSize = 16.sp, lineHeight = 21.sp, maxLines = 3, overflow = TextOverflow.Ellipsis, color = if (busy != null) palette.accentInk else palette.secondary)
            val now = live.history.lastOrNull()
            Row(Modifier.padding(top = 10.dp).height(24.dp), horizontalArrangement = Arrangement.spacedBy(22.dp)) {
                if (now != null) { Speed("arrow-down", palette.download, now.down); Speed("arrow-up", palette.upload, now.up) }
            }
            Box(Modifier.padding(vertical = 6.dp).height(30.dp)) { if (live.history.size > 2 && live.history.any { it.down > 0 || it.up > 0 }) Sparkline(live.history, height = 30.dp) }
            // (not lazy: one below the edge must be there to have the focus again)
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                for ((vpn, label) in live.vpns) key(vpn) {
                    val st = live.services[vpn]?.state ?: "unknown"
                    val on = st == "active"
                    Item(s, page, "tv-vpn-$vpn", vpn == live.vpns.firstOrNull()?.first, { s.ask(s.action(ServiceAction(name, vpn, if (on) "restart" else "start"), live)) }) { focused ->
                        StatusDot(if (on) palette.online else if (st == "failed") palette.danger else palette.offline, on = on, size = 10.dp)
                        Text(label, Modifier.weight(1f), fontSize = 18.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(if (focused) (if (on) tr("Restart") else tr("Start")) else if (on) tr("running") else serviceStateLabel(st), fontSize = 16.sp, color = LocalContentColor.current.copy(alpha = 0.8f))
                    }
                }
                if (u != null && updates) key("updates") {
                    Item(s, page, "tv-updates", false, { s.ask(s.updates(name, u)) }) { focused ->
                        LucideIcon("arrow-up", size = 20.dp)
                        Text(tr("Install Updates"), Modifier.weight(1f), fontSize = 18.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                        val n = (u.security ?: 0) + u.programs.count { it.newer }
                        Text("$n", fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = if (focused) LocalContentColor.current else palette.warning)
                    }
                }
                key("reboot") {
                    Item(s, page, "tv-reboot", live.vpns.isEmpty() && devices.isEmpty(), { s.ask(s.action(ServiceAction(name, "reboot", "reboot"), live)) }) { focused ->
                        LucideIcon("power", size = 20.dp)
                        Text(tr("Reboot"), Modifier.weight(1f), fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                        if (u?.reboot == true) Text(tr("Restart needed"), fontSize = 16.sp, color = if (focused) LocalContentColor.current else palette.warning)
                    }
                }
                if (only) key("forget") {
                    Item(s, page, "tv-forget", false, { s.open(TvServers.Page.Forget) }) { LucideIcon("trash-2", size = 20.dp); Text(tr("Remove from This TV…"), fontSize = 18.sp, fontWeight = FontWeight.SemiBold) }
                }
            }
        }
        Column(Modifier.weight(1.1f).fillMaxHeight()) {
            Text(tr("Devices"), Modifier.padding(start = 4.dp, top = 8.dp, bottom = 10.dp), fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = palette.secondary)
            val at = remember { devices.indexOfFirst { "tv-device-${it.name}" == s.focus[page] }.coerceAtLeast(0) }
            LazyColumn(Modifier.weight(1f), rememberLazyListState((at - FIRST_LIST).coerceAtLeast(0)), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                items(devices, key = { it.name }) { d ->
                    val n = d.name
                    val r = live.rates[n]?.takeIf { live.isOnline(n) }
                    val pause = live.usage?.paused?.get(n)
                    Item(s, page, "tv-device-$n", live.vpns.isEmpty() && d == devices.firstOrNull(), { s.open(TvServers.Page.Device(name, n)) }) { focused ->
                        DeviceAvatar(live.kind(n), live.isOnline(n), size = 36.dp, name = n)
                        Column(Modifier.weight(1f)) {
                            Text(live.title(n), fontSize = 18.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(pause?.label ?: seen(live, n), fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                                color = if (pause != null && !focused) palette.warning else LocalContentColor.current.copy(alpha = 0.75f))
                        }
                        if (r != null) Text("↓ ${formatRate(r.down)}", fontSize = 14.sp, maxLines = 1, color = LocalContentColor.current.copy(alpha = 0.8f))
                    }
                }
            }
        }
    }
}

@Composable
private fun Item(s: TvServers, page: TvServers.Page, tag: String, isFirst: Boolean, press: () -> Unit, content: @Composable androidx.compose.foundation.layout.RowScope.(Boolean) -> Unit) =
    TvPress(press, Modifier.padding(horizontal = 4.dp).fillMaxWidth().then(kept(s, page, tag, isFirst)), grow = 1.015f, content = content)

private fun seen(live: ServerLive, n: String): String =
    if (live.isOnline(n)) live.via(n) ?: tr("Connected") else live.lastSeen(n)?.let { tr("Last seen %@", relative(it)) } ?: tr("Not connected")

@Composable
private fun Speed(icon: String, tint: Color, v: Double) = Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
    LucideIcon(icon, size = 18.dp, tint = tint)
    Text(formatRate(v), fontSize = 17.sp, color = palette.secondary)
}

@Composable
private fun Device(s: TvServers, page: TvServers.Page.Device, live: ServerLive) {
    val n = page.device
    val u = live.usage?.usage?.get(n) ?: DeviceUsage()
    val limit = live.usage?.limits?.get(n)
    val pause = live.usage?.paused?.get(n)
    val busy = s.busy(page.server).value
    Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(48.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            DeviceAvatar(live.kind(n), live.isOnline(n), size = 84.dp, name = n)
            Text(live.title(n), Modifier.padding(top = 18.dp), fontSize = 36.sp, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(busy ?: pause?.label ?: seen(live, n), Modifier.padding(top = 6.dp).testTag("tv-device-state"), fontSize = 19.sp, lineHeight = 26.sp,
                color = if (busy != null) palette.accentInk else if (pause != null) palette.warning else palette.secondary)
            // (only a later last day brings an expired one back, and that needs a date)
            if (pause?.reason != "expired") TvButton(if (pause == null) tr("Pause Internet…") else tr("Resume Internet…"), if (pause == null) "pause" else "play",
                { s.ask(s.pause(page.server, n, live, pause == null)) }, Modifier.padding(top = 26.dp).focusRequester(first()).testTag("tv-pause"), size = 20)
            else TvButton(tr("Back"), null, { s.back() }, Modifier.padding(top = 26.dp).focusRequester(first()).testTag("tv-pause"), size = 20)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Fact(tr("Today"), formatBytes(u.today))
            Fact(tr("This month"), formatBytes(u.month))
            limit?.let { l -> Fact(tr("Limit"), l.summary); l.tightest(u)?.let { t -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) { UsageMeter(t.fraction, width = 150.dp); Text(t.text, fontSize = 15.sp, color = palette.secondary) } } }
            live.rates[n]?.takeIf { live.isOnline(n) }?.let { Fact(tr("Now"), "↓ ${formatRate(it.down)}   ↑ ${formatRate(it.up)}") }
            for (c in live.connections(n)) Fact(c.vpn, tr("From %@", c.from))
        }
    }
}

@Composable
private fun Fact(name: String, value: String) = Column {
    Text(name, fontSize = 15.sp, color = palette.secondary)
    Text(value, fontSize = 21.sp, lineHeight = 27.sp, fontWeight = FontWeight.Medium)
}

// MARK: the PIN

/** The digits, and what's typed as dots. A remote with number keys can use them. */
@Composable
private fun Pad(enabled: Boolean, press: (String) -> Unit) {
    fun key(k: String) { if (enabled) press(k) }
    val held = remember { mutableSetOf<Key>() }         // (one held down comes again and again: it's one digit)
    val five = first()
    Column(
        Modifier.onPreviewKeyEvent { e ->
            val d = DIGITS.indexOfFirst { e.key in it }
            if (d < 0) false else { if (e.type == KeyEventType.KeyDown) { if (held.add(e.key)) key("$d") } else held.remove(e.key); true }
        }, verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        for (row in listOf("123", "456", "789", " 0⌫")) Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            for (c in row) {
                if (c == ' ') Box(Modifier.width(92.dp))
                else TvPress({ key("$c") }, Modifier.width(92.dp).then(if (c == '5') Modifier.focusRequester(five) else Modifier).testTag(if (c == '⌫') "tv-key-back" else "tv-key-$c")) {
                    Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                        if (c == '⌫') LucideIcon("delete", size = 24.dp, label = tr("Delete")) else Text("$c", fontSize = 26.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
    }
}

/** What's typed after one more key. (From what is typed now, not from what the screen shows: two keys can come before it's drawn again.) */
private fun after(typed: String, k: String) = if (k == "⌫") typed.dropLast(1) else if (typed.length < TvPin.LENGTH) typed + k else typed

private val DIGITS = listOf(
    setOf(Key.Zero, Key.NumPad0), setOf(Key.One, Key.NumPad1), setOf(Key.Two, Key.NumPad2), setOf(Key.Three, Key.NumPad3), setOf(Key.Four, Key.NumPad4),
    setOf(Key.Five, Key.NumPad5), setOf(Key.Six, Key.NumPad6), setOf(Key.Seven, Key.NumPad7), setOf(Key.Eight, Key.NumPad8), setOf(Key.Nine, Key.NumPad9),
)

/** Left what it's about, right the digits. */
@Composable
private fun WithPad(title: String, text: String, note: String?, bad: Boolean, typed: String, enabled: Boolean, press: (String) -> Unit) {
    Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(56.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, Modifier.testTag("tv-ask"), fontSize = 34.sp, lineHeight = 41.sp, fontWeight = FontWeight.Bold)
            Text(text, Modifier.padding(top = 10.dp), fontSize = 19.sp, lineHeight = 26.sp, color = palette.secondary)
            val said = tr("%lld of %lld digits", typed.length, TvPin.LENGTH)
            Row(Modifier.padding(top = 30.dp).semantics { contentDescription = said }, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                repeat(TvPin.LENGTH) { i -> Box(Modifier.size(22.dp).border(2.dp, palette.accentInk, CircleShape).clip(CircleShape).background(if (i < typed.length) palette.accentInk else Color.Transparent)) }
            }
            // (its place is kept, so nothing moves when it says something)
            Text(note ?: "", Modifier.padding(top = 16.dp).heightIn(min = 52.dp).semantics { liveRegion = LiveRegionMode.Polite }.testTag("tv-pin-note"), fontSize = 18.sp, lineHeight = 25.sp, color = if (bad) palette.warning else palette.secondary)
        }
        Pad(enabled, press)
    }
}

@Composable
private fun Ask(s: TvServers, c: TvChange) {
    var typed by remember(c) { mutableStateOf("") }
    var wrong by remember(c) { mutableStateOf(false) }
    var wait by remember(c) { mutableIntStateOf(s.pin.wait) }
    LaunchedEffect(c, wrong, wait > 0) { while (true) { wait = s.pin.wait; if (wait == 0) break; delay(250) } }
    WithPad(c.title, c.text, when {
        wait > 0 -> tr("Too many wrong tries. Try again in %@. Forgot the PIN? Send the servers to this TV again.", if (wait < 60) tr("%lld s", wait) else tr("%lld min", (wait + 59) / 60))
        wrong -> tr("That isn't the PIN.")
        else -> tr("Type the PIN to go on, or press Back to leave it.")
    }, wrong || wait > 0, typed, wait == 0 && !s.checking) press@{ k ->
        val t = after(typed, k)
        if (t == typed) return@press
        typed = t
        if (t.length < TvPin.LENGTH) { if (t.isNotEmpty()) wrong = false }
        else s.confirm(t) { right -> if (!right) { typed = ""; wrong = true; wait = s.pin.wait } }
    }
}

@Composable
private fun NewPin(s: TvServers) {
    var typed by remember { mutableStateOf("") }
    var one by remember { mutableStateOf<String?>(null) }
    var note by remember { mutableStateOf<String?>(null) }
    val n = s.store.servers.size
    WithPad(
        if (one == null) tr("Choose a PIN") else tr("The same PIN again"),
        sentences(if (n == 1) tr("%@ is on this TV.", s.store.servers.first().name) else tr("%lld servers are on this TV.", n),
            tr("Anyone can look at them here. Changing something, such as restarting a VPN, asks for this PIN.")),
        note ?: tr("Press Back to go on without: then this TV only shows them."), note != null, typed, true,
    ) { k ->
        val t = after(typed, k)
        typed = t
        if (t.length == TvPin.LENGTH) {
            typed = ""
            when (one) {
                null -> { one = t; note = null }
                t -> if (s.choosePin(t)) s.enter() else { one = null; note = tr("The TV couldn't keep the PIN. Try again.") }
                else -> { one = null; note = tr("Those weren't the same. Choose a PIN again.") }
            }
        } else if (t.isNotEmpty()) note = null
    }
}

@Composable
private fun NoPin(s: TvServers) = Message("lock", palette.warning, tr("Changes need a PIN"), tr("None was chosen on this TV. Send your servers to it again from your phone or computer: then you can choose one.")) {
    TvButton(tr("OK"), null, { s.back() }, Modifier.focusRequester(first()).testTag("tv-no-pin"), main = true, size = 22)
}

@Composable
private fun Forget(s: TvServers) {
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center) {
        Text(tr("Remove the servers from this TV?"), fontSize = 36.sp, fontWeight = FontWeight.Bold)
        Text(tr("The TV forgets how to manage them, and the PIN. The servers and their devices stay as they are, and so does this TV's own connection."),
            Modifier.padding(top = 10.dp, bottom = 28.dp).width(640.dp), fontSize = 19.sp, lineHeight = 26.sp, color = palette.secondary)
        Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            TvButton(tr("Cancel"), null, { s.back() }, Modifier.focusRequester(first()).testTag("tv-forget-no"), size = 20)
            TvPress({ s.forgetAll() }, Modifier.testTag("tv-forget-yes"), fill = palette.dangerFill, ink = Color.White) { Text(tr("Remove"), fontSize = 20.sp, fontWeight = FontWeight.SemiBold) }
        }
    }
}
