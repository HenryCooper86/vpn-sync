// Send to TV: a device's WireGuard profile to the VPN Sync app on a TV that shows its address and code (docs/tv-app.md).
// From a device's page or menu, or from the TV's QR code, which opens the app with both filled in.
package local.vpnsync.ui.devices

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.withContext
import local.vpnsync.model.DeviceKind
import local.vpnsync.store.Store
import local.vpnsync.store.said
import local.vpnsync.store.wireGuardProfile
import local.vpnsync.tr
import local.vpnsync.tv.TvAddress
import local.vpnsync.tv.TvCode
import local.vpnsync.tv.TvProfile
import local.vpnsync.tv.TvSender
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.mainButtonColors
import local.vpnsync.ui.palette

internal class SendToTvModel(
    val store: Store, server: String, device: String?, scanned: TvAddress? = null,
    private val send: (TvAddress, TvProfile) -> TvSender.Result = { a, p -> TvSender.send(a, p) },
) {
    var sheet: Sheet? = null
    /** Whether the server and device are chosen here (the TV's QR code doesn't say whose it is). */
    val choosing = device == null
    var server by mutableStateOf(server); private set
    var device by mutableStateOf(device); private set
    var at by mutableStateOf(scanned?.at ?: "")
    var code by mutableStateOf(scanned?.let { TvCode.shown(it.code) } ?: "")
    var working by mutableStateOf(false); private set
    var sent by mutableStateOf(false); private set
    var error by mutableStateOf<String?>(null); private set

    private var job: Job? = null
    private var closed = false
    /** On its way to the TV: from here on it can't be taken back. */
    private var sending = false

    val live get() = store.live[server]
    val devices: List<String> get() = live?.devices?.map { it.name }.orEmpty()
    val to: TvAddress? get() = TvAddress.of(at, code)
    val ready: Boolean get() = !working && device != null && to != null
    /** What is wrong with the address, once it's typed whole: only a TV on the home network is sent to. */
    val addressProblem: Boolean get() = at.count { it == '.' } >= 3 && !at.endsWith(".") && TvAddress.of(at, "0".repeat(TvCode.LENGTH)) == null

    fun choose(server: String) { if (server != this.server) { this.server = server; device = null; suggest() } }
    fun pick(device: String) { this.device = device }

    /** The device that is a TV, when there is just one: the likely one. */
    fun suggest() {
        if (!choosing || device != null) return
        val l = live ?: return
        device = devices.singleOrNull { l.kind(it) == DeviceKind.tv || l.kind(it) == DeviceKind.androidTV }
    }

    fun go() {
        val a = to ?: return
        val d = device ?: return
        val s = server
        if (!ready) return
        working = true; error = null
        job = store.launchChange {
            try {
                val conf = store.wireGuardProfile(s, d)
                if (conf == null) { error = tr("%@ has no WireGuard profile, which is what the TV connects with.", live?.title(d) ?: d); return@launchChange }
                if (closed) return@launchChange
                sending = true
                val r = if (store.demo) TvSender.Result.Sent else withContext(store.io) { send(a, TvProfile(s, d, conf)) }
                if (r == TvSender.Result.Sent) { sent = true; code = ""; sheet?.dismissLabel = tr("Done") }
                else error = said(r, a)
                // (too late to stop it, so at least it's said)
                if (closed) store.show(error ?: tr("%@ is on the TV", store.live[s]?.title(d) ?: d))
            } catch (e: CancellationException) { throw e } catch (e: Exception) { error = said(e) } finally { working = false; sending = false }
        }
    }

    /** The sheet was closed: what isn't on its way yet stays here. */
    fun close() { closed = true; if (!sending) job?.cancel() }

    private fun said(r: TvSender.Result, a: TvAddress): String = when (r) {
        TvSender.Result.Sent -> ""
        TvSender.Result.TooOld -> tr("The TV's VPN Sync is too old for this. Update it there first.")
        TvSender.Result.NoTV -> listOfNotNull(
            tr("No TV answered at %@. Its code must still be on the screen, both must be on the same network, and any other VPN app on the TV must be off.", a.at),
            if (store.vpnOn()) tr("A VPN is on here too: turn it off while you send.") else null,
        ).joinToString(" ")
        TvSender.Result.WrongCode -> tr("That isn't the code on the TV. After 10 wrong ones the TV needs a new code.")
        TvSender.Result.Disguised -> tr("This profile has the stronger disguise, which the TV app can't use yet.")
        TvSender.Result.NotTaken -> tr("The TV didn't take the profile.")
        TvSender.Result.Unknown -> tr("The connection to the TV broke off, so it isn't known whether it has the profile. Look at the TV.")
    }
}

internal fun openSendToTv(sheets: Sheets, store: Store, server: String, device: String) = show(sheets, SendToTvModel(store, server, device))

/** The app was opened by the TV's QR code: whose profile it gets is asked, and nothing is sent before Send. */
internal fun openScannedTv(sheets: Sheets, store: Store, link: String) {
    val a = TvAddress.parse(link)
    val server = store.chosenServer?.takeIf { store.live[it] != null } ?: store.servers.firstOrNull()?.name
    when {
        a == null -> sheets.toast(tr("That isn't the code of a TV on your network."))
        server == null -> sheets.toast(tr("Add your server to this app first, then scan the TV's code again."))
        else -> show(sheets, SendToTvModel(store, server, null, a))
    }
}

private fun show(sheets: Sheets, m: SendToTvModel) {
    m.sheet = sheets.show(tr("Send to TV"), dismissLabel = tr("Cancel"), onClose = { m.close() }) { SendToTvContent(m) }
}

@Composable
internal fun SendToTvContent(m: SendToTvModel) {
    val live = m.live
    val d = m.device
    val title = d?.let { live?.title(it) ?: it }
    LaunchedEffect(m.server) { if (m.choosing) { if (m.devices.isEmpty()) live?.refreshDevices(); m.suggest() } }
    Column(Modifier.fillMaxWidth()) {
        if (m.sent) {
            FormSection(footer = tr("The TV has its own copy now. Nothing was kept on this device.")) {
                row {
                    Row(RowPadding.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        LucideIcon("circle-check", size = 22.dp, tint = palette.online)
                        Text(tr("%@ is on the TV", title ?: ""), fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
                row { NoteRow(tr("Press Connect on the TV. The first time, Android asks there whether VPN Sync may set up a VPN.")) }
            }
            return@Column
        }
        if (m.choosing) FormSection(header = tr("Whose profile")) {
            if (m.store.servers.size > 1) row { MenuPicker(tr("Server"), m.store.servers.map { it.name to it.name }, m.server) { m.choose(it) } }
            if (m.devices.isEmpty()) row { ProgressRow(tr("Asking %@…", m.server)) }
            else row {
                MenuPicker<String?>(tr("Device"), listOfNotNull(if (d == null) null to tr("Choose…") else null) + m.devices.map { it to (live?.title(it) ?: it) }, d) { it?.let(m::pick) }
            }
        }
        FormSection(
            header = if (m.choosing) tr("The TV") else tr("%@ on %@", title ?: "", m.server),
            footer = tr("On the TV, open VPN Sync and choose Add from Phone or Computer. It shows both. Send only to your own TV: the profile is a key to your VPN."),
        ) {
            row { RowTextField(m.at, { m.at = it }, tr("Address, like %@", "192.168.1.20:47800"), RowPadding.fillMaxWidth().testTag("tv-send-at"), enabled = !m.working, description = tr("Address on the TV")) }
            if (m.addressProblem) row { NoteRow(tr("That isn't an address on a home network."), palette.warning) }
            row { RowTextField(m.code, { m.code = it.uppercase() }, tr("Code, like %@", "7K2M-9QXA-4TBE"), RowPadding.fillMaxWidth().testTag("tv-send-code"), enabled = !m.working, description = tr("Code on the TV")) }
        }
        if (d != null && live?.wgOnline(d) == true) FormSection {
            row { NoteRow(tr("%@ is connected with WireGuard right now. If that isn't this TV, send another device's profile: two can't use one at the same time.", title ?: d), palette.warning) }
        }
        FormError(m.error)
        Button({ m.go() }, Modifier.fillMaxWidth().padding(top = 18.dp).heightIn(min = 46.dp).testTag("tv-send-go"), enabled = m.ready, colors = mainButtonColors()) {
            if (m.working) Spinner() else Text(tr("Send"), fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}
