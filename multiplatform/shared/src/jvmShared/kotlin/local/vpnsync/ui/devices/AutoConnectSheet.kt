// Connect Automatically…, from a device's page: when its VPN turns itself on, and a one-time link that sets it up
// (app/AutoConnectSheet.swift). What the choices are is in model/AutoConnect.kt.
package local.vpnsync.ui.devices

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import local.vpnsync.model.AutoConnect
import local.vpnsync.model.DeviceKind
import local.vpnsync.model.Subscription
import local.vpnsync.model.reason
import local.vpnsync.model.tooOld
import local.vpnsync.model.toolsTooOld
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.autoConnectLink
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.mainButtonColors
import local.vpnsync.ui.palette

/** The Wi-Fi networks trusted, for every device (whoever has several has the same home), one a line. */
private const val savedWiFi = "trustedWiFi"

internal class AutoConnectModel(
    val store: Store, val server: String, val device: String, val live: ServerLive, private val made: () -> Unit = {},
) {
    var sheet: Sheet? = null
    val kind: DeviceKind get() = live.kind(device)
    var mode by mutableStateOf(AutoConnect.modes(live.kind(device)).firstOrNull() ?: AutoConnect.Mode.always)
    var wifi by mutableStateOf(store.prefs.string(savedWiFi).orEmpty().split("\n").filter { it.isNotEmpty() }); private set
    /** The name being typed; null while none is. */
    var typing by mutableStateOf<String?>(null)
    /** Whether subscriptions, which the page is served with, are on; null until the server says. */
    var on by mutableStateOf<Boolean?>(null); private set
    var asking by mutableStateOf(false); private set
    var working by mutableStateOf(false); private set
    /** A secret: only here, and gone with the sheet. */
    var link by mutableStateOf<String?>(null); private set
    var showCode by mutableStateOf(false)
    var error by mutableStateOf<String?>(null); private set
    private var closed = false

    val ready: Boolean get() = on == true && !working && AutoConnect.ready(mode, wifi)

    fun closed() { closed = true }

    private fun keep(list: List<String>) {
        wifi = list
        store.prefs.setString(savedWiFi, list.joinToString("\n").ifEmpty { null })
    }

    fun remove(name: String) = keep(wifi - name)

    fun add() {
        val n = AutoConnect.clean(typing ?: return)
        if (n.isEmpty() || AutoConnect.problem(n, wifi) != null) return
        keep(wifi + n)
        typing = null
    }

    suspend fun check() {
        if (asking || on != null) return
        asking = true; error = null
        try {
            val r = store.run(server, "/usr/local/sbin/vpn-sub status", timeout = 30)
            val s = if (r.code == 0) Subscription.parse(r.text) else null
            if (s == null) error = if (r.tooOld("vpn-sub", "status")) toolsTooOld(server) else r.reason("vpn-sub")
            else on = s.on
        } catch (e: CancellationException) { throw e } catch (e: Exception) { error = said(e) } finally { asking = false }
    }

    fun make(code: Boolean) {
        if (!ready) return
        working = true; error = null; typing = null
        store.launchChange {
            try {
                val a = store.autoConnectLink(server, device, mode, wifi)
                made()
                if (closed) return@launchChange
                link = a; showCode = code
                sheet?.dismissLabel = tr("Done")
                // (not over the lock, or once the app is left)
                if (!code && store.canShareText && !store.locked && !store.inBackground) store.shareText(a)
            } catch (e: CancellationException) { throw e } catch (e: Exception) { error = said(e) } finally { working = false }
        }
    }
}

internal fun openAutoConnect(sheets: Sheets, store: Store, server: String, device: String, live: ServerLive, made: () -> Unit = {}) {
    val m = AutoConnectModel(store, server, device, live, made)
    m.sheet = sheets.show(tr("Connect Automatically"), dismissLabel = tr("Cancel"), onClose = m::closed) { AutoConnectContent(m) }
}

/** The room from which the three choices, and the two buttons, stand side by side. */
private val roomy = 440.dp

@Composable
internal fun AutoConnectContent(m: AutoConnectModel) {
    LaunchedEffect(Unit) { m.check() }
    val title = m.live.title(m.device)
    val who = m.live.usage?.person?.get(m.device) ?: title
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val wide = maxWidth >= roomy
        Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(
                tr("%@ on %@", title, m.server), fontSize = 14.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth(),
            )
            val link = m.link
            if (link == null) Choices(m, title, who, wide) else Ready(m, link, who)
            m.error?.let { Text(it, fontSize = 13.sp, lineHeight = 17.sp, color = palette.warning, modifier = Modifier.padding(horizontal = 12.dp)) }
            if (link == null) MakeButtons(m, wide)
        }
    }
}

@Composable
private fun Choices(m: AutoConnectModel, title: String, who: String, wide: Boolean) {
    val modes = AutoConnect.modes(m.kind)
    val card: @Composable (AutoConnect.Mode, Modifier) -> Unit = { x, modifier -> ModeCard(x, x == m.mode, !m.working, modifier) { m.mode = x } }
    if (wide) Row(Modifier.fillMaxWidth().height(IntrinsicSize.Max).selectableGroup(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        for (x in modes) card(x, Modifier.weight(1f).fillMaxHeight())
    } else Column(Modifier.fillMaxWidth().selectableGroup(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        for (x in modes) card(x, Modifier.fillMaxWidth())
    }
    Card(padding = 0.dp) {
        if (m.mode == AutoConnect.Mode.away) {
            Trusted(m)
            HorizontalDivider(thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
        }
        DayStrip(title, AutoConnect.day(m.mode, m.wifi))
    }
    val quiet = MaterialTheme.colorScheme.onSurfaceVariant
    if (m.on == false) {
        Text(tr("Subscriptions are off on %@. Turn them on in VPN Sync on the Mac: the + next to its services.", m.server),
            fontSize = 13.sp, lineHeight = 17.sp, color = palette.warning, modifier = Modifier.padding(horizontal = 12.dp))
        Text(tr("Setup links need subscriptions: the page uses their certificate."), fontSize = 12.sp, lineHeight = 16.sp, color = quiet,
            modifier = Modifier.padding(horizontal = 12.dp))
    } else Row(Modifier.padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        LucideIcon(if (m.kind == DeviceKind.mac || m.kind == DeviceKind.laptop) "laptop" else "smartphone", size = 16.dp, tint = quiet,
            modifier = Modifier.padding(top = 1.dp))
        Text(AutoConnect.note(who, m.kind), fontSize = 13.sp, lineHeight = 17.sp, color = quiet)
    }
}

@Composable
private fun ModeCard(mode: AutoConnect.Mode, chosen: Boolean, enabled: Boolean, modifier: Modifier, choose: () -> Unit) {
    val p = palette
    val shape = RoundedCornerShape(16.dp)
    Column(
        modifier.clip(shape).background(if (chosen) p.accent.copy(alpha = if (p.dark) 0.38f else 0.14f) else p.panel)
            .border(if (chosen) 2.dp else 1.dp, if (chosen) p.accentInk else p.rim, shape)
            .selectable(chosen, enabled = enabled, role = Role.RadioButton, onClick = choose)
            .testTag("auto-${mode.name}").padding(horizontal = 12.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Text(mode.title, fontSize = 14.sp, lineHeight = 19.sp, fontWeight = FontWeight.SemiBold)
        Text(mode.about, fontSize = 13.sp, lineHeight = 17.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** Chips and the Add Wi-Fi button are this tall. */
private val chipHeight = 34.dp

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Trusted(m: AutoConnectModel) {
    val p = palette
    Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(tr("Wi-Fi you trust"), fontSize = 15.sp, lineHeight = 19.sp, fontWeight = FontWeight.SemiBold)
            Text(
                if (m.wifi.isEmpty()) tr("Add at least one, like the one at home. The VPN turns off by itself there.") else tr("The VPN turns off by itself on these."),
                fontSize = 13.sp, lineHeight = 17.sp, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for (n in m.wifi) Row(
                Modifier.heightIn(min = chipHeight).clip(CircleShape).background(p.pill).border(1.dp, p.rim, CircleShape).padding(start = 12.dp, end = 2.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                LucideIcon("wifi", size = 14.dp, tint = p.accentInk)
                Text(n, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                Box(
                    Modifier.size(30.dp).clip(CircleShape).clickable(enabled = !m.working, role = Role.Button) { m.remove(n) },
                    contentAlignment = Alignment.Center,
                ) { LucideIcon("x", size = 13.dp, label = tr("Remove %@", n), tint = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
            if (m.typing == null) {
                val edge = MaterialTheme.colorScheme.outline
                Row(
                    Modifier.heightIn(min = chipHeight).clip(CircleShape).clickable(enabled = !m.working, role = Role.Button) { m.typing = "" }
                        .drawBehind {
                            val w = 1.dp.toPx()
                            drawRoundRect(edge, Offset(w / 2, w / 2), Size(size.width - w, size.height - w), CornerRadius(size.height / 2),
                                style = Stroke(w, pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 3.dp.toPx()))))
                        }
                        .testTag("auto-add").padding(horizontal = 14.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp),
                ) {
                    LucideIcon("plus", size = 14.dp)
                    Text(tr("Add Wi-Fi"), fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
        m.typing?.let { NameField(m, it) }
    }
}

/** The name of a Wi-Fi to add, typed where the button was. */
@Composable
private fun NameField(m: AutoConnectModel, name: String) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    val problem = AutoConnect.problem(name, m.wifi)
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(
                name, { m.typing = it }, Modifier.weight(1f).focusRequester(focus).testTag("auto-name"),
                placeholder = { Text(tr("Name of the Wi-Fi"), maxLines = 1, overflow = TextOverflow.Ellipsis) },
                singleLine = true, isError = problem != null, shape = RoundedCornerShape(14.dp),
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false, imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { m.add() }),
            )
            Button(m::add, enabled = AutoConnect.clean(name).isNotEmpty() && problem == null, colors = mainButtonColors(), modifier = Modifier.testTag("auto-take")) {
                Text(tr("Add"))
            }
        }
        Text(problem ?: tr("Exactly as the device shows it, with capitals."), fontSize = 12.sp, lineHeight = 16.sp,
            color = if (problem != null) palette.warning else MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** Four places of a day, and whether the VPN is on there. */
@Composable
private fun DayStrip(name: String, stops: List<AutoConnect.Stop>) {
    val p = palette
    val onInk = if (p.dark) Color(0xFF4FD6A2) else Color(0xFF0B6B4A)
    Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text(tr("A day with %@", name), fontSize = 15.sp, lineHeight = 19.sp, fontWeight = FontWeight.SemiBold)
        // (from the bottom: a place that takes two lines leaves the bars level)
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for (s in stops) Column(
                Modifier.weight(1f).semantics(mergeDescendants = true) {},
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                Text(s.place, fontSize = 13.sp, lineHeight = 16.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
                Box(Modifier.fillMaxWidth().height(5.dp).clip(CircleShape).background(if (s.on) p.online else p.offline.copy(alpha = 0.4f)))
                Text(if (s.on) tr("VPN on") else tr("VPN off"), fontSize = 12.sp, lineHeight = 15.sp, fontWeight = FontWeight.Medium,
                    color = if (s.on) onInk else MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
            }
        }
    }
}

@Composable
private fun MakeButtons(m: AutoConnectModel, wide: Boolean) {
    val code: @Composable (Modifier) -> Unit = { SecondButton("qr-code", tr("Show QR Code"), m.ready, it.testTag("auto-qr")) { m.make(code = true) } }
    val send: @Composable (Modifier) -> Unit = { modifier ->
        Button({ m.make(code = false) }, modifier.heightIn(min = 44.dp).testTag("auto-send"), enabled = m.ready, colors = mainButtonColors()) {
            ButtonLabel("link", tr("Send Setup Link"))
        }
    }
    if (wide) Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        if (m.working || m.asking) Spinner()
        Spacer(Modifier.weight(1f))
        code(Modifier)
        send(Modifier)
    } else Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (m.working || m.asking) Spinner()
        send(Modifier.fillMaxWidth())
        code(Modifier.fillMaxWidth())
    }
}

@Composable
private fun SecondButton(icon: String, label: String, enabled: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val p = palette
    OutlinedButton(
        onClick, modifier.heightIn(min = 44.dp), enabled = enabled, border = BorderStroke(1.dp, p.rim),
        contentPadding = PaddingValues(horizontal = 18.dp, vertical = 8.dp),
        colors = ButtonDefaults.outlinedButtonColors(containerColor = p.pill, contentColor = MaterialTheme.colorScheme.onSurface),
    ) { ButtonLabel(icon, label) }
}

@Composable
private fun ButtonLabel(icon: String, label: String) {
    LucideIcon(icon, size = 16.dp)
    Spacer(Modifier.width(8.dp))
    Text(label, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
}

/** The link once it's made: to send, copy or scan. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Ready(m: AutoConnectModel, link: String, who: String) {
    val store = m.store
    Card(padding = 20.dp) {
        Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(14.dp)) {
            if (m.showCode || store.platform.tv) QRImage(link, maxWidth = 240.dp)
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(tr("The link is ready"), fontSize = 17.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
                Text(tr("It works for 24 hours and opens once. Send it only to %@: it holds the device's keys.", who),
                    fontSize = 13.sp, lineHeight = 17.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
            }
            Text(link, fontSize = 12.sp, fontFamily = FontFamily.Monospace, color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1, overflow = TextOverflow.MiddleEllipsis, modifier = Modifier.widthIn(max = 400.dp).testTag("auto-link"))
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally), verticalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                if (store.canShareText) SecondButton("share", tr("Share…"), true) { store.shareText(link) }
                if (!store.platform.tv) SecondButton("copy", tr("Copy Link"), true) { store.copySecret(link, tr("Setup link copied")) }
                if (!m.showCode && !store.platform.tv) SecondButton("qr-code", tr("Show QR Code"), true) { m.showCode = true }
            }
        }
    }
}
