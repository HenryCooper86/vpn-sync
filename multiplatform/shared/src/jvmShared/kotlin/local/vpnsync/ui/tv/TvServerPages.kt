// The servers on the TV (docs/tv-app.md): how they are, who is connected, and the everyday actions behind the PIN.
package local.vpnsync.ui.tv

import local.vpnsync.tv.TvWork
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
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
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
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
import androidx.compose.ui.unit.IntOffset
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
import local.vpnsync.ui.StatusDot
import local.vpnsync.ui.UsageMeter
import local.vpnsync.ui.palette
import local.vpnsync.ui.relative
import local.vpnsync.ui.server.serviceStateLabel

@Composable
internal fun TvServerPages(s: TvServers, page: TvServers.Page) {
    BackPress { s.back() }
    LaunchedEffect(s.unlocked) { while (s.unlocked) { delay(10_000); s.lockIfLeft() } }
    val start = remember(page) { Start(s.focus[page]) }
    CompositionLocalProvider(LocalStart provides start) { Box(Modifier.fillMaxSize().onPreviewKeyEvent {
        s.touched()
        // (the time was over with this key: what is still drawn doesn't get it, nor anything else of a page that is gone)
        s.page != page
    }) {
        when (page) {
            TvServers.Page.All -> All(s)
            is TvServers.Page.One -> s.store.live[page.server]?.let { One(s, page, it) } ?: LaunchedEffect(page) { s.open(null) }
            is TvServers.Page.Device -> s.store.live[page.server]?.let { Device(s, page, it) } ?: LaunchedEffect(page) { s.open(null) }
            is TvServers.Page.Manage -> s.store.live[page.server]?.let { TvManage(s, page, it) } ?: LaunchedEffect(page) { s.open(null) }
            is TvServers.Page.Work -> s.works[page.server]?.let { Work(s, page, it) } ?: LaunchedEffect(page) { if (s.page == page) s.back() }
            is TvServers.Page.Ask -> if (s.unlocked) Sure(s, page.change) else if (s.pin.exists) Ask(s, page.change) else NoPin(s)
            TvServers.Page.NewPin -> NewPin(s)
            TvServers.Page.Forget -> Forget(s)
        }
        // what a change says when it's done
        s.store.toast?.let { t ->
            Text(t, Modifier.align(Alignment.BottomCenter).then(if (page is TvServers.Page.Manage) Modifier.padding(bottom = 27.dp) else Modifier).clip(RoundedCornerShape(16.dp)).background(Color.White).padding(horizontal = 24.dp, vertical = 14.dp)
                .semantics { liveRegion = LiveRegionMode.Polite }.testTag("tv-said"), color = FOCUS_INK, fontSize = 18.sp, fontWeight = FontWeight.Medium)
        }
    } }
}

/**
 * What gets the focus when a page opens: read before anything is drawn. Android gives the focus to whatever is there first,
 * such as Remove the Servers below a list whose rows come a moment later, and that isn't where one was.
 */
private class Start(var at: String?) { var had = false }
private val LocalStart = compositionLocalOf { Start(null) }

/** Something to press that has the focus again when one comes [Back][TvServers.back] to its page; the first one has it at first. */
@Composable
private fun kept(s: TvServers, page: TvServers.Page, tag: String, isFirst: Boolean): Modifier {
    // (looked at once: the focus moves on, and this must not run after it)
    val start = LocalStart.current
    val mine = remember(page) { !start.had && (start.at?.let { it == tag } ?: isFirst) }
    return (if (mine) Modifier.focusRequester(first()) else Modifier).onFocusChanged { if (it.isFocused) { if (mine) start.had = true; s.focus[page] = tag } }.testTag(tag)
}

private val FIRST_LIST = 3

/** The top of every page here, always in the same place: what it's about, how that is, and at the right what [end] adds. */
@Composable
private fun Header(title: String, state: String, stateTag: String, color: Color = palette.secondary, lead: (@Composable () -> Unit)? = null, end: @Composable () -> Unit = {}) {
    Row(Modifier.fillMaxWidth().heightIn(min = 72.dp).padding(bottom = 18.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(18.dp)) {
        lead?.invoke()
        Column(Modifier.weight(1f)) {
            Text(title, fontSize = 34.sp, lineHeight = 40.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(state, Modifier.testTag(stateTag), fontSize = 18.sp, lineHeight = 24.sp, maxLines = 2, overflow = TextOverflow.Ellipsis, color = color)
        }
        end()
    }
}

@Composable
private fun All(s: TvServers) {
    val page = TvServers.Page.All
    val servers = s.store.servers
    Column(Modifier.fillMaxSize()) {
        Header(tr("Your servers"), if (s.pin.exists) tr("Anyone can look. Changes ask for the PIN.") else tr("This TV has no PIN, so it only shows them."), "tv-all-state")
        val at = remember { servers.indexOfFirst { "tv-one-${it.name}" == s.focus[page] }.coerceAtLeast(0) }
        val list = rememberLazyListState((at - FIRST_LIST).coerceAtLeast(0))
        TvGroup(null, Modifier.weight(1f, fill = false)) {
            LazyColumn(Modifier.weight(1f, fill = false).fades({ list.canScrollBackward }, { list.canScrollForward }), list) {
                items(servers, key = { it.name }) { c ->
                    val live = s.store.live[c.name] ?: return@items
                    TvRow({ s.open(TvServers.Page.One(c.name)) }, kept(s, page, "tv-one-${c.name}", c == servers.first())) { focused ->
                        LinkDot(live)
                        Column(Modifier.weight(1f)) {
                            Text(c.name, fontSize = 21.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            val attention = attention(live)
                            Text(attention ?: state(live), fontSize = 16.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, color = if (attention != null && !focused) palette.warning else LocalContentColor.current.copy(alpha = 0.7f))
                        }
                        if (live.link == ServerLive.Link.Live) Text(tr("%lld online", live.onlineNames.size), fontSize = 18.sp, maxLines = 1)
                        TvEnd("chevron-right", focused)
                    }
                }
            }
        }
        TvGroup(null, Modifier.padding(top = 16.dp)) {
            TvRow({ s.open(TvServers.Page.Forget) }, kept(s, page, "tv-forget", false)) { LucideIcon("trash-2", size = 22.dp); TvName(tr("Remove the Servers from This TV…")) }
        }
    }
}

@Composable
internal fun LinkDot(live: ServerLive, size: androidx.compose.ui.unit.Dp = 12.dp) = StatusDot(when (live.link) {
    ServerLive.Link.Live -> palette.online
    is ServerLive.Link.Retrying -> palette.warning
    else -> palette.offline
}, on = live.link == ServerLive.Link.Live, size = size)

/** One line on how it is. */
internal fun state(live: ServerLive): String = when (val l = live.link) {
    ServerLive.Link.Off, ServerLive.Link.Connecting -> tr("Connecting…")
    is ServerLive.Link.Retrying -> l.why
    ServerLive.Link.Live -> tr("Running")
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
    val busy = s.doing(name)
    // (the live stream only counts the newer versions; what they are takes a reading)
    LaunchedEffect(live.link == ServerLive.Link.Live, live.upkeep?.summary) { if (live.link == ServerLive.Link.Live) x.loadUpkeep(name, s.store) }
    val u = ServerUpkeep.newest(live.upkeep, live.upkeepTime, x.upkeep, x.upkeepTime)
    val devices = live.allDevices
    val work = s.works[name]
    val updates = work != null || u != null && s.canUpdate(u)
    val only = s.store.servers.size == 1
    // (what had the focus may be gone, such as Install Updates once they're installed: then the first one has it)
    val start = LocalStart.current
    remember(page) {
        val here = live.vpns.map { "tv-vpn-${it.first}" } + devices.map { "tv-device-${it.name}" } + "tv-more" + "tv-reboot" + listOfNotNull("tv-updates".takeIf { updates }, "tv-forget".takeIf { only })
        if (start.at !in here) { start.at = null; s.focus.remove(page) }
    }
    val waits = live.link is ServerLive.Link.Retrying
    Column(Modifier.fillMaxSize()) {
        val speed = live.history.lastOrNull()?.takeIf { live.link == ServerLive.Link.Live }?.let { "   ↓ ${formatRate(it.down)}   ↑ ${formatRate(it.up)}" } ?: ""
        Header(name, busy ?: (state(live) + speed), "tv-one-state", if (busy != null) palette.accentInk else if (waits) palette.warning else palette.secondary, lead = { if (busy != null) TvSpinner(20.dp) else LinkDot(live, 16.dp) }) {
            live.health?.takeIf { live.link == ServerLive.Link.Live }?.let { h ->
                Row(horizontalArrangement = Arrangement.spacedBy(28.dp)) { Load(tr("CPU"), h.cpu / 100.0); Load(tr("Memory"), h.memFraction); Load(tr("Disk"), h.diskFraction) }
            }
        }
        Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(24.dp)) {
            // (not lazy: one below the edge must be there to have the focus again)
            val scroll = rememberScrollState()
            Column(Modifier.weight(1f).fades({ scroll.canScrollBackward }, { scroll.canScrollForward }).verticalScroll(scroll), verticalArrangement = Arrangement.spacedBy(16.dp)) {
                if (live.vpns.isNotEmpty()) TvGroup(tr("VPNs")) {
                    for ((vpn, label) in live.vpns) key(vpn) {
                        val st = live.services[vpn]?.state ?: "unknown"
                        val on = st == "active"
                        Item(s, page, "tv-vpn-$vpn", vpn == live.vpns.firstOrNull()?.first, { s.ask(s.action(ServiceAction(name, vpn, if (on) "restart" else "start"), live)) }) { focused ->
                            StatusDot(if (on) palette.online else if (st == "failed") palette.danger else palette.offline, on = on, size = 10.dp)
                            TvName(label)
                            Text(if (focused) (if (on) tr("Restart") else tr("Start")) else if (on) tr("running") else serviceStateLabel(st), fontSize = 17.sp, color = LocalContentColor.current.copy(alpha = if (focused) 1f else 0.7f))
                            TvEnd(if (on) "rotate-cw" else "play", focused)
                        }
                    }
                }
                TvGroup(tr("Server")) {
                    key("manage") {
                        Item(s, page, "tv-more", live.vpns.isEmpty() && devices.isEmpty(), { s.manage(name) }) { focused -> LucideIcon("settings", size = 22.dp); TvName(tr("Manage This Server…")); TvEnd("chevron-right", focused) }
                    }
                    if (work != null) key("updates") {
                        Item(s, page, "tv-updates", false, { s.open(TvServers.Page.Work(name)) }) { focused ->
                            if (!work.ended) TvSpinner(22.dp) else LucideIcon(if (work.allDone) "circle-check" else "triangle-alert", size = 22.dp, tint = if (work.allDone) palette.online else palette.warning)
                            TvName(if (!work.ended) tr("Installing Updates") else if (work.allDone) tr("Updates Installed") else tr("Not everything was installed"))
                            if (!work.ended) Text(tr("%lld of %lld", work.at, work.steps.size), fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                            TvEnd("chevron-right", focused)
                        }
                    } else if (u != null && updates) key("updates") {
                        Item(s, page, "tv-updates", false, { s.ask(s.updates(name, u)) }) { focused ->
                            LucideIcon("arrow-up", size = 22.dp)
                            TvName(tr("Install Updates"))
                            Text("${s.toInstall(u)}", fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = if (focused) LocalContentColor.current else palette.warning)
                        }
                    }
                    key("reboot") {
                        Item(s, page, "tv-reboot", false, { s.ask(s.action(ServiceAction(name, "reboot", "reboot"), live)) }) { focused ->
                            LucideIcon("power", size = 22.dp)
                            TvName(tr("Reboot"))
                            if (u?.reboot == true) Text(tr("Restart needed"), fontSize = 17.sp, color = if (focused) LocalContentColor.current else palette.warning)
                        }
                    }
                    if (only) key("forget") {
                        Item(s, page, "tv-forget", false, { s.open(TvServers.Page.Forget) }) { LucideIcon("trash-2", size = 22.dp); TvName(tr("Remove from This TV…")) }
                    }
                }
            }
            val at = remember { devices.indexOfFirst { "tv-device-${it.name}" == s.focus[page] }.coerceAtLeast(0) }
            val list = rememberLazyListState((at - FIRST_LIST).coerceAtLeast(0))
            if (devices.isNotEmpty()) TvGroup(tr("Devices"), Modifier.weight(1.15f), tr("%lld of %lld online", devices.count { live.isOnline(it.name) }, devices.size)) {
                LazyColumn(Modifier.fades({ list.canScrollBackward }, { list.canScrollForward }), list) {
                    items(devices, key = { it.name }) { d ->
                        val n = d.name
                        val r = live.rates[n]?.takeIf { live.isOnline(n) }
                        val pause = live.usage?.paused?.get(n)
                        val inUse = live.usage?.inUse?.get(n)
                        Item(s, page, "tv-device-$n", live.vpns.isEmpty() && d == devices.firstOrNull(), { s.open(TvServers.Page.Device(name, n)) }) { focused ->
                            DeviceAvatar(live.kind(n), live.isOnline(n), size = 38.dp, name = n)
                            Column(Modifier.weight(1f)) {
                                Text(live.title(n), fontSize = 19.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(pause?.label ?: inUse?.label ?: seen(live, n), fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                                    color = if ((pause != null || inUse != null) && !focused) palette.warning else LocalContentColor.current.copy(alpha = 0.7f))
                            }
                            if (r != null) Text("↓ ${formatRate(r.down)}", fontSize = 15.sp, maxLines = 1, color = LocalContentColor.current.copy(alpha = 0.8f))
                            TvEnd("chevron-right", focused)
                        }
                    }
                }
            }
        }
    }
}

/** The updates of a server while they're installed: every part with what it's at and how long it takes, and what came of it at the end. */
@Composable
private fun Work(s: TvServers, page: TvServers.Page.Work, w: TvWork) {
    // (the time goes on by itself)
    var tick by remember { mutableIntStateOf(0) }
    LaunchedEffect(w.ended) { while (!w.ended) { delay(1000); tick++ } }
    Column(Modifier.fillMaxSize()) {
        Header(if (!w.ended) tr("Updating %@", page.server) else if (w.allDone) tr("%@ is up to date", page.server) else tr("Not everything was installed"),
            if (!w.ended) tr("Step %lld of %lld. You can leave this page. Keep the TV on until it's done.", w.at, w.steps.size) else if (w.allDone) tr("All updates are installed.") else tr("Below is what went wrong. You can try again."),
            "tv-work-state")
        val scroll = rememberScrollState()
        TvGroup(null, Modifier.weight(1f, fill = false)) {
            Column(Modifier.fades({ scroll.canScrollBackward }, { scroll.canScrollForward }).verticalScroll(scroll)) {
                for ((i, t) in w.steps.withIndex()) Row(Modifier.fillMaxWidth().heightIn(min = 60.dp).padding(horizontal = 20.dp, vertical = 9.dp).alpha(if (t.state == TvWork.State.Waits) 0.6f else 1f).semantics(mergeDescendants = true) {}.testTag("tv-step-$i"),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    Box(Modifier.size(26.dp), contentAlignment = Alignment.Center) {
                        when (t.state) {
                            TvWork.State.Works -> TvSpinner(24.dp)
                            TvWork.State.Done -> LucideIcon("circle-check", size = 24.dp, tint = palette.online)
                            TvWork.State.Failed -> LucideIcon("triangle-alert", size = 24.dp, tint = palette.warning)
                            TvWork.State.Waits -> Box(Modifier.size(18.dp).border(2.dp, palette.secondary, CircleShape))
                        }
                    }
                    Column(Modifier.weight(1f)) {
                        Text(t.name, fontSize = 19.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        val note = if (t.state == TvWork.State.Works) t.now() else t.note
                        if (note != null) Text(note, fontSize = 15.sp, lineHeight = 20.sp, maxLines = 3, overflow = TextOverflow.Ellipsis, color = if (t.state == TvWork.State.Failed) palette.warning else palette.secondary)
                    }
                    Text(when (t.state) {
                        TvWork.State.Waits -> if (w.ended) tr("Not installed") else tr("Waiting")
                        else -> { tick; "%d:%02d".format(t.seconds / 60, t.seconds % 60) }
                    }, fontSize = 17.sp, color = palette.secondary)
                }
            }
        }
        TvButton(if (w.ended) tr("Done") else tr("Leave It Running"), if (w.ended) "check" else null, { s.back() }, kept(s, page, "tv-work-close", true).padding(top = 18.dp).widthIn(min = 220.dp).heightIn(min = 56.dp), main = w.ended)
    }
}

/** How full or busy something is: its name, the percentage, and a bar that turns orange where it runs low. */
@Composable
private fun Load(name: String, part: Double) = Column(Modifier.width(112.dp).semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(7.dp)) {
    val f = part.coerceIn(0.0, 1.0).toFloat()
    Row {
        Text(name, Modifier.weight(1f), fontSize = 15.sp, color = palette.secondary, maxLines = 1)
        Text("${(part * 100).toInt()}%", fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
    }
    Box(Modifier.fillMaxWidth().height(6.dp).clip(CircleShape).background(LocalContentColor.current.copy(alpha = 0.14f))) {
        Box(Modifier.fillMaxWidth(f).height(6.dp).clip(CircleShape).background(if (part >= 0.9) palette.warning else palette.accentInk))
    }
}

@Composable
private fun Item(s: TvServers, page: TvServers.Page, tag: String, isFirst: Boolean, press: () -> Unit, content: @Composable androidx.compose.foundation.layout.RowScope.(Boolean) -> Unit) =
    TvRow(press, kept(s, page, tag, isFirst), content = content)

/** What it's connected with, or when it was. (Where from is on its own page.) */
private fun seen(live: ServerLive, n: String): String =
    if (live.isOnline(n)) live.connections(n).joinToString(clauseSep) { it.vpn }.ifEmpty { tr("Connected") } else live.lastSeen(n)?.let { tr("Last seen %@", relative(it)) } ?: tr("Not connected")

@Composable
private fun Device(s: TvServers, page: TvServers.Page.Device, live: ServerLive) {
    val n = page.device
    val u = live.usage?.usage?.get(n) ?: DeviceUsage()
    val limit = live.usage?.limits?.get(n)
    val pause = live.usage?.paused?.get(n)
    val busy = s.doing(page.server)
    Column(Modifier.fillMaxSize()) {
        Header(live.title(n), busy ?: pause?.label ?: if (live.isOnline(n)) tr("Connected") else seen(live, n), "tv-device-state",
            if (busy != null) palette.accentInk else if (pause != null) palette.warning else palette.secondary, lead = { DeviceAvatar(live.kind(n), live.isOnline(n), size = 60.dp, name = n) })
        // (only a later last day brings an expired one back, and that needs a date)
        val b = kept(s, page, "tv-pause", true).widthIn(min = 250.dp).heightIn(min = 60.dp)
        Row(Modifier.padding(top = 4.dp, bottom = 26.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
        if (pause?.reason != "expired") TvButton(if (pause == null) tr("Pause Internet…") else tr("Resume Internet…"), if (pause == null) "pause" else "play", { s.ask(s.pause(page.server, n, live, pause == null)) }, b, size = 22)
        else TvButton(tr("Back"), null, { s.back() }, b, size = 22)
        TvButton(tr("Manage This Device…"), "settings", { s.manage(page.server, n) }, kept(s, page, "tv-device-more", false).heightIn(min = 60.dp), size = 22)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(24.dp)) {
            TvGroup(tr("Data"), Modifier.weight(1f)) {
                Fact(tr("Today"), formatBytes(u.today))
                Fact(tr("This month"), formatBytes(u.month))
                live.usage?.places?.get(n)?.let { Fact(tr("Places at once"), it.summary) }
                limit?.let { l ->
                    Fact(tr("Limit"), l.summary)
                    l.tightest(u)?.let { t ->
                        Row(Modifier.padding(start = 20.dp, end = 20.dp, bottom = 12.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                            UsageMeter(t.fraction, width = 170.dp); Text(t.text, fontSize = 15.sp, color = palette.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
            }
            TvGroup(tr("Connection"), Modifier.weight(1f)) {
                live.rates[n]?.takeIf { live.isOnline(n) }?.let { Fact(tr("Now"), "↓ ${formatRate(it.down)}   ↑ ${formatRate(it.up)}") }
                val on = live.connections(n)
                for (c in on) Fact(c.vpn, tr("From %@", c.from))
                if (on.isEmpty()) Fact(seen(live, n), "")
                live.usage?.inUse?.get(n)?.let { inUse ->
                    Text(inUse.label, Modifier.padding(horizontal = 20.dp, vertical = 11.dp).testTag("tv-device-places"), fontSize = 18.sp, color = palette.warning)
                    for (network in inUse.networks) Text(network, Modifier.padding(start = 20.dp, end = 20.dp, bottom = 8.dp), fontSize = 16.sp, color = palette.secondary)
                }
            }
        }
    }
}

/** A line to read: the name left, what it is at the right. */
@Composable
private fun Fact(name: String, value: String) = Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 11.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
    Text(name, Modifier.weight(1f), fontSize = 18.sp, color = palette.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
    if (value.isNotEmpty()) Text(value, fontSize = 18.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
}

// MARK: the PIN

/** The digits. A remote with number keys can use those. */
@Composable
private fun Pad(enabled: Boolean, press: (String) -> Unit) {
    fun key(k: String) { if (enabled) press(k) }
    val held = remember { mutableSetOf<Key>() }         // (one held down comes again and again: it's one digit)
    val five = first()
    Column(
        Modifier.alpha(if (enabled) 1f else 0.5f).onPreviewKeyEvent { e ->
            val d = DIGITS.indexOfFirst { e.key in it }
            if (d < 0) false else { if (e.type == KeyEventType.KeyDown) { if (held.add(e.key)) key("$d") } else held.remove(e.key); true }
        }, verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        for (row in listOf("123", "456", "789", " 0⌫")) Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            for (c in row) {
                if (c == ' ') Box(Modifier.width(94.dp))
                else TvPress({ key("$c") }, Modifier.size(94.dp, 64.dp).then(if (c == '5') Modifier.focusRequester(five) else Modifier).testTag(if (c == '⌫') "tv-key-back" else "tv-key-$c"), middle = true) {
                    if (c == '⌫') LucideIcon("delete", size = 26.dp, label = tr("Delete")) else Text("$c", fontSize = 28.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

/** A box for each digit: a dot in those typed, and a bright edge around the next. */
@Composable
private fun Boxes(typed: Int, enabled: Boolean, bad: Boolean) {
    // (wrong: they shake their head once)
    val x = remember { Animatable(0f) }
    LaunchedEffect(bad) { if (bad) for (to in listOf(-9f, 8f, -6f, 4f, 0f)) x.animateTo(to, tween(55)) }
    val said = tr("%lld of %lld digits", typed, TvPin.LENGTH)
    Row(Modifier.padding(top = 28.dp).offset { IntOffset(x.value.dp.roundToPx(), 0) }.semantics { contentDescription = said }, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        repeat(TvPin.LENGTH) { i ->
            val shape = RoundedCornerShape(14.dp)
            val next = enabled && i == typed
            Box(Modifier.size(50.dp, 60.dp).clip(shape).background(if (next) palette.pill else palette.panel).border(if (next) 2.dp else 1.dp, if (next) palette.accentInk else if (bad) palette.warning else palette.rim, shape), contentAlignment = Alignment.Center) {
                if (i < typed) Box(Modifier.size(16.dp).clip(CircleShape).background(Color.White))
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

/** Left what it's about and what's typed, right the digits. */
@Composable
private fun WithPad(title: String, text: String, note: String?, bad: Boolean, typed: String, enabled: Boolean, press: (String) -> Unit) {
    Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(40.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, Modifier.testTag("tv-ask"), fontSize = 34.sp, lineHeight = 41.sp, fontWeight = FontWeight.Bold)
            Text(text, Modifier.padding(top = 8.dp), fontSize = 19.sp, lineHeight = 26.sp, color = palette.secondary)
            Boxes(typed.length, enabled, bad)
            // (its place is kept, so nothing moves when it says something)
            Text(note ?: "", Modifier.padding(top = 18.dp).heightIn(min = 76.dp).semantics { liveRegion = LiveRegionMode.Polite }.testTag("tv-pin-note"), fontSize = 18.sp, lineHeight = 25.sp, color = if (bad) palette.warning else palette.secondary)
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
        wrong -> if (s.pin.triesLeft == 1) tr("That isn't the PIN. After one more wrong try you have to wait.") else tr("That isn't the PIN.")
        else -> tr("Type the PIN to go on, or press Back to leave it.")
    }, wrong || wait > 0, typed, wait == 0 && !s.checking) press@{ k ->
        val t = after(typed, k)
        if (t == typed) return@press
        typed = t
        if (t.length < TvPin.LENGTH) { if (t.isNotEmpty()) wrong = false }
        else s.confirm(t) { right -> if (!right) { typed = ""; wrong = true; wait = s.pin.wait } }
    }
}

/** The PIN was typed not long ago: only the question, with Cancel first. */
@Composable
private fun Sure(s: TvServers, c: TvChange) {
    Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center) {
        Text(c.title, Modifier.testTag("tv-ask"), fontSize = 36.sp, lineHeight = 43.sp, fontWeight = FontWeight.Bold)
        Text(c.text, Modifier.padding(top = 10.dp, bottom = 28.dp).widthIn(max = 700.dp), fontSize = 19.sp, lineHeight = 26.sp, color = palette.secondary)
        Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            TvButton(tr("Cancel"), null, { s.back() }, Modifier.focusRequester(first(c)).testTag("tv-sure-no"), size = 20)
            TvButton(c.button, null, { s.yes() }, Modifier.testTag("tv-sure-yes"), main = true, size = 20)
        }
    }
}

@Composable
private fun NewPin(s: TvServers) {
    var typed by remember { mutableStateOf("") }
    var one by remember { mutableStateOf<String?>(null) }
    var note by remember { mutableStateOf<String?>(null) }
    val n = s.store.servers.size
    WithPad(
        if (one == null) tr("Choose a PIN of 6 digits") else tr("Type the same PIN again"),
        sentences(if (n == 1) tr("%@ is on this TV.", s.store.servers.first().name) else tr("%lld servers are on this TV.", n),
            tr("Anyone can look at them here. Restarting, pausing and updating ask for this PIN.")),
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
