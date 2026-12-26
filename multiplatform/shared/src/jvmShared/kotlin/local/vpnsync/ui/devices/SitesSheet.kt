// Choose Sites, from a device's page or menu: which sites use the VPN on it (vpn-sub sites), and where one goes
// (app/SitesSheet.swift, ios SitesViews.swift). A phone has the three ways in one bar and leaves with Done until
// something is changed; a wide window has them as cards.
package local.vpnsync.ui.devices

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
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
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import local.vpnsync.model.ServerSites
import local.vpnsync.model.answerLost
import local.vpnsync.model.toolsTooOld
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.said
import local.vpnsync.store.sites
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LocalSheet
import local.vpnsync.ui.LocalWide
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.SheetAction
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.palette
import local.vpnsync.ui.server.SmallButton
import local.vpnsync.ui.server.secondaryColor
import local.vpnsync.ui.server.openSetUp

/** What the sheet holds: the choice as it is on the server and as it's being changed, and what's typed. */
internal class SitesModel(val sheets: Sheets, val store: Store, val server: String, val device: String, val title: String) {
    var me: Sheet? = null
    var sites by mutableStateOf<ServerSites?>(null)
    var saved by mutableStateOf<ServerSites?>(null); private set
    /** It couldn't be read. */
    var error by mutableStateOf<String?>(null); private set
    var needsTools by mutableStateOf(false); private set
    /** No subscriptions on this server yet. */
    var isOff by mutableStateOf(false); private set
    var loading by mutableStateOf(false); private set
    var saving by mutableStateOf(false); private set
    var failed by mutableStateOf<String?>(null); private set
    var typed by mutableStateOf("")
    var adding by mutableStateOf(false)
    var newSite by mutableStateOf("")

    /** Something is different from what the server has. */
    val changed: Boolean get() = sites?.let { s -> saved?.let { !it.same(s) } } ?: false
    val canSave: Boolean get() = !saving && changed && sites?.complete == true

    fun change(to: (ServerSites) -> ServerSites) {
        if (saving) return
        sites = sites?.let(to)
        failed = null
    }

    fun add() {
        val d = ServerSites.site(newSite) ?: return
        change { s -> if (d in s.own || s.own.size >= ServerSites.most) s else s.copy(own = s.own + d) }
        newSite = ""; adding = false
    }

    fun start() {
        if (sites == null && !loading) store.launchWork { load() }
    }

    suspend fun load() {
        if (loading) return
        loading = true; error = null; needsTools = false; isOff = false
        try {
            val s = store.sites(server, device)
            sites = s; saved = s
        } catch (e: CancellationException) { throw e } catch (e: Exception) {
            val why = said(e)
            needsTools = why == toolsTooOld(server)
            isOff = ServerSites.off(why)
            error = if (isOff) tr("This works by site name, in the device's subscription. Turn subscriptions on for %@ first.", server) else why
        } finally { loading = false }
    }

    fun save() {
        val s = sites ?: return
        if (!canSave) return
        saving = true; failed = null; adding = false
        store.launchChange {
            try {
                store.sites(server, device, s)
                done()
            } catch (e: CancellationException) { throw e } catch (e: Exception) {
                // with its answer lost it may be saved all the same: what the server has is read again
                if (answerLost(e)) {
                    store.waitForTools(server, 60)
                    val now = try { store.sites(server, device) } catch (c: CancellationException) { throw c } catch (_: Exception) { null }
                    if (now != null && now.same(s)) { done(); return@launchChange }
                }
                failed = said(e)
                // (left meanwhile: said all the same)
                if (sheets.stack.none { it === me }) store.show(said(e))
            } finally { saving = false }
        }
    }

    private fun done() {
        saved = sites
        sheets.close(me)
    }
}

internal fun openSites(sheets: Sheets, store: Store, server: String, device: String, live: ServerLive) {
    val m = SitesModel(sheets, store, server, device, live.title(device))
    m.me = sheets.open(tr("Choose Sites")) { SitesContent(m) }
}

@Composable
internal fun SitesContent(m: SitesModel) {
    val wide = LocalWide.current
    val sheet = LocalSheet.current
    LaunchedEffect(Unit) { m.start() }
    // a wide window has Cancel and Save from the start; a phone only once there is something to save
    val editing = m.saving || if (wide) m.sites != null else m.changed
    val leave = if (editing) tr("Cancel") else tr("Done")
    // (a phone has its own large heading, so its bar names the device)
    val bar = if (wide) tr("Choose Sites") else m.title
    LaunchedEffect(editing, leave, bar) {
        sheet?.title = bar
        sheet?.dismissLabel = leave
        sheet?.action = if (editing) SheetAction(tr("Save"), enabled = { m.canSave }) { m.save() } else null
    }
    Column(Modifier.fillMaxWidth().padding(top = 2.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        if (wide) {
            Text(tr("%@ on %@", m.title, m.server), fontSize = 14.sp, color = secondaryColor, textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth())
        } else {
            Column(Modifier.padding(horizontal = 4.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(tr("Choose Sites"), fontSize = 30.sp, lineHeight = 34.sp, fontWeight = FontWeight.Bold)
                Text(tr("Which sites use the VPN"), fontSize = 15.sp, color = secondaryColor)
            }
        }
        val s = m.sites
        if (s == null) Asking(m) else Choices(m, s, wide)
    }
}

@Composable
private fun Asking(m: SitesModel) {
    val error = m.error
    Card(padding = 0.dp) {
        if (error == null) ProgressRow(tr("Asking %@…", m.server))
        else Column(RowPadding.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            val quiet = m.needsTools || m.isOff
            Text(error, fontSize = 14.sp, lineHeight = 19.sp, textAlign = TextAlign.Center, color = if (quiet) MaterialTheme.colorScheme.onSurface else palette.danger)
            if (m.isOff) Text(tr("Turn them on in VPN Sync on the Mac."), fontSize = 13.sp, lineHeight = 17.sp, textAlign = TextAlign.Center, color = secondaryColor)
            if (m.needsTools) SmallButton(tr("Set Up…")) { m.sheets.close(m.me); openSetUp(m.sheets, m.store, m.server, toolsOnly = true) }
            else SmallButton(tr("Try Again"), enabled = !m.loading) { m.store.launchWork { m.load() } }
        }
    }
}

@Composable
private fun Choices(m: SitesModel, s: ServerSites, wide: Boolean) {
    if (wide) ModeCards(m, s) else ModeBar(m, s)
    Card(radius = if (wide) 16.dp else 20.dp, padding = 0.dp) {
        if (s.mode != ServerSites.Mode.everything) {
            Picked(m, s, wide)
            HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
        }
        WhereTo(m, s, wide)
    }
    m.failed?.let { Text(it, fontSize = 13.sp, lineHeight = 17.sp, color = palette.danger, modifier = Modifier.padding(horizontal = 6.dp)) }
    if (m.saving) {
        Row(Modifier.padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Spinner()
            Text(tr("Working on %@…", m.server), fontSize = 14.sp, color = secondaryColor)
        }
    }
    val ends = if (s.mode == ServerSites.Mode.everything) tr("Every site sees %@'s address.", m.server) else tr("The direct ones see the device's own address.")
    val clash = tr("Clash apps follow this by themselves, by site name. Others send everything through %@.", m.server)
    if (wide) {
        Card(radius = 16.dp, padding = 0.dp) {
            About("refresh-cw", tr("Subscription apps"), clash)
            HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
            About("triangle-alert", tr("WireGuard and OpenVPN"), tr("Can only send China direct, and need a new profile."))
        }
        Small(ends)
    } else {
        Column(Modifier.padding(horizontal = 6.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Small(ends)
            for ((title, text) in listOf(tr("Subscription apps") to clash, tr("WireGuard and OpenVPN") to tr("Can only send China direct, and need a new profile."))) {
                Column(Modifier.semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(1.dp)) {
                    Text(title, fontSize = 13.sp, lineHeight = 17.sp, fontWeight = FontWeight.SemiBold, color = secondaryColor)
                    Small(text)
                }
            }
        }
    }
}

@Composable
private fun Small(text: String) = Text(text, fontSize = 13.sp, lineHeight = 17.sp, color = secondaryColor)

@Composable
private fun About(icon: String, title: String, text: String) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 11.dp).semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Box(Modifier.size(34.dp).clip(RoundedCornerShape(10.dp)).background(palette.track), contentAlignment = Alignment.Center) {
            LucideIcon(icon, size = 18.dp, tint = palette.accentInk)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(title, fontSize = 14.sp, lineHeight = 18.sp, fontWeight = FontWeight.SemiBold)
            Small(text)
        }
    }
}

// MARK: which way

private val chosenFill: Color @Composable get() = palette.accent.copy(alpha = if (palette.dark) 0.34f else 0.13f)

/** A phone's three ways in one bar, names only. */
@Composable
private fun ModeBar(m: SitesModel, s: ServerSites) {
    Row(
        Modifier.fillMaxWidth().height(IntrinsicSize.Max).clip(RoundedCornerShape(15.dp)).background(palette.track).padding(3.dp).selectableGroup(),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        for (mode in ServerSites.Mode.entries) {
            val on = s.mode == mode
            val shape = RoundedCornerShape(12.dp)
            Box(
                Modifier.weight(1f).fillMaxHeight().heightIn(min = 44.dp).clip(shape).background(if (on) chosenFill else Color.Transparent)
                    .border(2.dp, if (on) palette.accentInk else Color.Transparent, shape)
                    .selectable(on, enabled = !m.saving, role = Role.RadioButton) { m.change { it.copy(mode = mode) } }
                    .testTag("sites-mode-${mode.name}").padding(horizontal = 6.dp, vertical = 6.dp),
                contentAlignment = Alignment.Center,
            ) { Text(mode.title, fontSize = 14.sp, lineHeight = 18.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center) }
        }
    }
}

@Composable
private fun ModeCards(m: SitesModel, s: ServerSites) {
    Row(Modifier.fillMaxWidth().height(IntrinsicSize.Max).selectableGroup(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        for (mode in ServerSites.Mode.entries) {
            val on = s.mode == mode
            val shape = RoundedCornerShape(14.dp)
            Column(
                Modifier.weight(1f).fillMaxHeight().clip(shape).background(if (on) chosenFill else palette.panel)
                    .border(if (on) 2.dp else 1.dp, if (on) palette.accentInk else palette.rim, shape)
                    .selectable(on, enabled = !m.saving, role = Role.RadioButton) { m.change { it.copy(mode = mode) } }
                    .testTag("sites-mode-${mode.name}").padding(horizontal = 14.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                Text(mode.title, fontSize = 14.sp, lineHeight = 18.sp, fontWeight = FontWeight.SemiBold)
                Text(mode.about, fontSize = 12.sp, lineHeight = 16.sp, color = secondaryColor)
            }
        }
    }
}

// MARK: which sites

@Composable
private fun Picked(m: SitesModel, s: ServerSites, wide: Boolean) {
    val height = if (wide) 30.dp else 44.dp
    val size = if (wide) 13.sp else 15.sp
    Column(
        Modifier.fillMaxWidth().alpha(if (m.saving) 0.5f else 1f).padding(horizontal = if (wide) 16.dp else 14.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text(s.pickTitle, fontSize = if (wide) 14.sp else 16.sp, fontWeight = FontWeight.SemiBold)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for (g in ServerSites.Group.entries) {
                val on = g in s.groups
                Row(
                    Modifier.height(height).clip(CircleShape).background(if (on) chosenFill else palette.pill)
                        .border(1.dp, if (on) palette.accentInk else palette.rim, CircleShape)
                        .toggleable(on, enabled = !m.saving, role = Role.Checkbox) { to -> m.change { it.copy(groups = if (to) it.groups + g else it.groups - g) } }
                        .testTag("sites-group-${g.name}").padding(horizontal = 13.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp),
                ) {
                    if (on) LucideIcon("circle-check", size = 14.dp)
                    Text(g.title, fontSize = size, fontWeight = FontWeight.SemiBold, maxLines = 1)
                }
            }
        }
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for (d in s.own) {
                Row(
                    Modifier.height(height).clip(CircleShape).background(palette.pill).border(1.dp, palette.rim, CircleShape).padding(start = 13.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    // (a long one shows both its ends)
                    Text(if (d.length > 28) d.take(14) + "…" + d.takeLast(12) else d, fontSize = size, fontWeight = FontWeight.SemiBold, maxLines = 1)
                    val remove = tr("Remove %@", d)
                    Box(
                        Modifier.fillMaxHeight().width(if (wide) 32.dp else 40.dp)
                            .clickable(enabled = !m.saving, role = Role.Button) { m.change { it.copy(own = it.own - d) } }
                            .testTag("sites-remove-$d").semantics { contentDescription = remove },
                        contentAlignment = Alignment.Center,
                    ) { LucideIcon("x", size = 14.dp, tint = secondaryColor) }
                }
            }
            if (!m.adding && s.own.size < ServerSites.most) {
                val dash = secondaryColor
                Row(
                    Modifier.height(height).clip(CircleShape)
                        .drawBehind {
                            val w = 1.dp.toPx()
                            drawRoundRect(
                                dash, Offset(w / 2, w / 2), Size(this.size.width - w, this.size.height - w), CornerRadius(this.size.height / 2),
                                style = Stroke(w, pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 3.dp.toPx()))),
                            )
                        }
                        .clickable(enabled = !m.saving, role = Role.Button) { m.adding = true }.testTag("sites-add").padding(horizontal = 13.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    LucideIcon("plus", size = 14.dp)
                    Text(tr("Add a site"), fontSize = size, fontWeight = FontWeight.SemiBold, maxLines = 1)
                }
            }
        }
        if (m.adding) {
            val focus = remember { FocusRequester() }
            LaunchedEffect(Unit) { focus.requestFocus() }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Field(
                    m.newSite, { m.newSite = it }, "example.com", tr("Add a site"), "sites-new", !m.saving,
                    if (wide) Modifier.width(210.dp) else Modifier.weight(1f), Modifier.focusRequester(focus), done = m::add,
                )
                SmallButton(tr("Add"), enabled = !m.saving && ServerSites.site(m.newSite) != null, prominent = true) { m.add() }
            }
        }
    }
}

@Composable
private fun Field(
    value: String, change: (String) -> Unit, example: String, label: String, tag: String, enabled: Boolean,
    modifier: Modifier, input: Modifier = Modifier, done: () -> Unit = {},
) {
    val shape = RoundedCornerShape(10.dp)
    val wide = LocalWide.current
    Box(
        modifier.heightIn(min = if (wide) 34.dp else 44.dp).clip(shape).background(palette.track).border(1.dp, palette.rim, shape).padding(horizontal = 12.dp),
        contentAlignment = Alignment.CenterStart,
    ) {
        BasicTextField(
            value, { change(it.take(300)) }, singleLine = true, enabled = enabled,
            textStyle = TextStyle(fontSize = 15.sp, color = MaterialTheme.colorScheme.onSurface), cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false, imeAction = ImeAction.Done),
            keyboardActions = KeyboardActions(onDone = { done(); defaultKeyboardAction(ImeAction.Done) }),
            modifier = input.fillMaxWidth().testTag(tag).semantics { contentDescription = label },
        )
        if (value.isEmpty()) Text(example, fontSize = 15.sp, color = MaterialTheme.colorScheme.outline, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun WhereTo(m: SitesModel, s: ServerSites, wide: Boolean) {
    val label = tr("Where does a site go?")
    val through = s.throughVPN(m.typed)
    val result: @Composable () -> Unit = {
        if (through == null) {
            Text(if (m.typed.isEmpty()) tr("Type a site to see") else tr("That isn't a site"), fontSize = 14.sp, color = secondaryColor)
        } else {
            val good = if (palette.dark) Color(0xFF5FE0AC) else Color(0xFF0B7A52)
            Row(
                Modifier.semantics(mergeDescendants = true) {},
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Box(Modifier.size(9.dp).clip(CircleShape).background(if (through) palette.online else palette.upload))
                Text(
                    if (through) tr("Through %@", m.server) else tr("Direct, without the VPN"),
                    fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = if (through) good else MaterialTheme.colorScheme.onSurface,
                )
            }
        }
    }
    Column(Modifier.fillMaxWidth().padding(horizontal = if (wide) 16.dp else 14.dp, vertical = 14.dp), verticalArrangement = Arrangement.spacedBy(9.dp)) {
        Text(label, fontSize = if (wide) 14.sp else 16.sp, fontWeight = FontWeight.SemiBold)
        if (wide) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Field(m.typed, { m.typed = it }, "youtube.com", label, "sites-try", true, Modifier.width(210.dp))
            result()
        } else {
            Field(m.typed, { m.typed = it }, "youtube.com", label, "sites-try", true, Modifier.fillMaxWidth())
            Box(Modifier.padding(top = 3.dp)) { result() }
        }
    }
}
