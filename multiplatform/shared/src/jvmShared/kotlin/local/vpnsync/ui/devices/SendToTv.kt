// Send to TV: one of a device's profiles (WireGuard, AmneziaWG or a link) to the VPN Sync app on a TV that shows its address and
// code (docs/tv-app.md).
// From a device's page or menu, or from the TV's QR code, which opens the app with both filled in.
package local.vpnsync.ui.devices

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.withContext
import local.vpnsync.link.LinkType
import local.vpnsync.link.ProfileCheck
import local.vpnsync.link.TypedProfile
import local.vpnsync.model.DeviceKind
import local.vpnsync.store.Store
import local.vpnsync.store.deviceProfiles
import local.vpnsync.store.said
import local.vpnsync.store.serversForTv
import local.vpnsync.store.withJumps
import local.vpnsync.tr
import local.vpnsync.tv.TvAddress
import local.vpnsync.tv.TvCode
import local.vpnsync.tv.TvHandOver
import local.vpnsync.tv.TvProfile
import local.vpnsync.tv.TvSender
import local.vpnsync.tv.TvServerKeys
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.link.TypeChoice
import local.vpnsync.ui.mainButtonColors
import local.vpnsync.ui.palette

/** The types a TV is sent. */
private val SENDABLE = setOf(LinkType.WireGuard, LinkType.AmneziaWG, LinkType.Reality, LinkType.Hysteria2, LinkType.Shadowsocks)

/** [TvSender.send], told the type of the profile that goes: what an old TV answers then means it's old. */
internal fun sendToTv(a: TvAddress, p: TvHandOver): TvSender.Result =
    TvSender.send(a, p, type = (p as? TvProfile)?.let { ProfileCheck.typeOf(it.conf) } ?: LinkType.WireGuard)

internal class SendToTvModel(
    val store: Store, server: String, device: String?, scanned: TvAddress? = null,
    /** Servers to manage from the TV, in place of a device's profile. */
    servers: Boolean = false,
    private val send: (TvAddress, TvHandOver) -> TvSender.Result = ::sendToTv,
) {
    var sheet: Sheet? = null
    /** Whether the server and device are chosen here (the TV's QR code doesn't say whose it is). */
    val choosing = device == null && !servers
    var servers by mutableStateOf(servers); private set
    /** The servers that go along; those they're reached through do too. */
    val picked = mutableStateListOf<String>().also { it += store.servers.map { s -> s.name } }
    val going: List<String> get() = store.withJumps(picked)
    var server by mutableStateOf(server); private set
    var device by mutableStateOf(device); private set
    var at by mutableStateOf(scanned?.at ?: "")
    var code by mutableStateOf(scanned?.let { TvCode.shown(it.code) } ?: "")
    var working by mutableStateOf(false); private set
    var sent by mutableStateOf(false); private set
    var error by mutableStateOf<String?>(null); private set
    /** The types the device's profile can be sent as, as far as they were looked up. */
    private var found by mutableStateOf<Set<LinkType>>(emptySet())
    /** The one the person chose; null: the usual one. */
    private var asked by mutableStateOf<LinkType?>(null)
    val type: LinkType get() = asked ?: usual(found)
    /** What there is to choose from: nothing, unless there is more than one, or the chosen one is gone. */
    val choices: List<LinkType> get() = if (found.size > 1 || asked?.let { it !in found } == true) LinkType.entries.filter { it in found } else emptyList()

    private var job: Job? = null
    private var closed = false
    /** On its way to the TV: from here on it can't be taken back. */
    private var sending = false

    val live get() = store.live[server]
    val devices: List<String> get() = live?.devices?.map { it.name }.orEmpty()
    val to: TvAddress? get() = TvAddress.of(at, code)
    val ready: Boolean get() = !working && (if (servers) picked.isNotEmpty() else device != null) && to != null
    /** What is wrong with the address, once it's typed whole: only a TV on the home network is sent to. */
    val addressProblem: Boolean get() = at.count { it == '.' } >= 3 && !at.endsWith(".") && TvAddress.of(at, "0".repeat(TvCode.LENGTH)) == null

    fun choose(server: String) { if (server != this.server) { this.server = server; device = null; forgetTypes(); suggest() } }
    fun pick(device: String) { if (device != this.device) { this.device = device; forgetTypes() } }
    fun useType(type: LinkType) { asked = type; error = null }
    private fun forgetTypes() { found = emptySet(); asked = null }
    private fun usual(of: Set<LinkType>): LinkType = if (LinkType.WireGuard in of) LinkType.WireGuard else of.minOrNull() ?: LinkType.WireGuard
    /** (One that a TV would refuse isn't one to choose. WireGuard's goes as it is, as it always did.) */
    private suspend fun profiles(server: String, device: String) = store.deviceProfiles(server, device).filter { (type, text) ->
        type == LinkType.WireGuard || type in SENDABLE && ProfileCheck.problemFromOutside(TypedProfile(type, text)) == null
    }

    /** Which types the device has, for the choice. What goes wrong is said by Send, which asks again. */
    suspend fun look() {
        if (servers || sent) return
        val s = server
        val d = device ?: return
        val types = try { profiles(s, d).keys } catch (e: CancellationException) { throw e } catch (_: Exception) { return }
        if (s == server && d == device) found = types
    }
    fun send(servers: Boolean) { if (choosing) { this.servers = servers; error = null } }
    fun toggle(name: String) { if (name in picked) picked -= name else picked += name }

    /** The device that is a TV, when there is just one: the likely one. */
    fun suggest() {
        if (!choosing || device != null) return
        val l = live ?: return
        device = devices.singleOrNull { l.kind(it) == DeviceKind.tv || l.kind(it) == DeviceKind.androidTV }
    }

    fun go() {
        if (servers) { goServers(); return }
        val a = to ?: return
        val d = device ?: return
        val s = server
        if (!ready) return
        working = true; error = null
        // (as it is when Send is pressed: a look that is still under way has offered nothing yet)
        val offered = choices.isNotEmpty()
        job = store.launchChange {
            try {
                val all = profiles(s, d)
                if (all.isEmpty()) { error = tr("%@ has no profile that the TV can connect with.", live?.title(d) ?: d); return@launchChange }
                if (closed) return@launchChange
                found = all.keys
                // (there is something to choose that the person hasn't seen: it's shown, and nothing goes yet)
                if (!offered && all.size > 1) { error = tr("%@ has more than one type. Choose one above, then press Send.", live?.title(d) ?: d); return@launchChange }
                // (a type that was chosen and is gone isn't swapped for another)
                val t = type
                val conf = all[t] ?: run { error = tr("%@ isn't set up for %@ on %@ any more. Choose another type to connect.", t.shown, live?.title(d) ?: d, s); return@launchChange }
                sending = true
                val r = if (store.demo) TvSender.Result.Sent else withContext(store.io) { send(a, TvProfile(s, d, conf)) }
                if (r == TvSender.Result.Sent) { sent = true; code = ""; sheet?.dismissLabel = tr("Done") }
                else error = said(r, a)
                // (too late to stop it, so at least it's said)
                if (closed) store.show(error ?: tr("%@ is on the TV", store.live[s]?.title(d) ?: d))
            } catch (e: CancellationException) { throw e } catch (e: Exception) { error = said(e) } finally { working = false; sending = false }
        }
    }

    private fun goServers() {
        val a = to ?: return
        if (!ready) return
        working = true; error = null
        job = store.launchChange {
            try {
                val keys = if (store.demo) emptyList() else store.serversForTv(picked.toList())
                if (closed) return@launchChange
                sending = true
                val r = if (store.demo) TvSender.Result.Sent else withContext(store.io) { send(a, TvServerKeys(keys)) }
                if (r == TvSender.Result.Sent) { sent = true; code = ""; sheet?.dismissLabel = tr("Done") }
                else error = said(r, a)
                if (closed) store.show(error ?: tr("Your servers are on the TV"))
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
        TvSender.Result.NotTaken -> if (servers) tr("The TV didn't take the servers.") else tr("The TV didn't take the profile.")
        TvSender.Result.Unknown -> if (servers) tr("The connection to the TV broke off, so it isn't known whether it has the servers. Look at the TV.") else tr("The connection to the TV broke off, so it isn't known whether it has the profile. Look at the TV.")
    }
}

internal fun openSendToTv(sheets: Sheets, store: Store, server: String, device: String) = show(sheets, SendToTvModel(store, server, device))

/** Servers to manage from a TV (Settings). */
internal fun openServersToTv(sheets: Sheets, store: Store) = show(sheets, SendToTvModel(store, "", null, servers = true))

/** The app was opened by the TV's QR code: what it gets is asked, and nothing is sent before Send. */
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
    LaunchedEffect(m.server, m.servers) { if (m.choosing && !m.servers) { if (m.devices.isEmpty()) live?.refreshDevices(); m.suggest() } }
    LaunchedEffect(m.server, d, m.servers) { m.look() }
    Column(Modifier.fillMaxWidth()) {
        if (m.sent) {
            FormSection(footer = if (m.servers) tr("To take them off again, choose Manage Servers there.") else tr("The TV has its own copy now. Nothing was kept on this device.")) {
                row {
                    Row(RowPadding.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        LucideIcon("circle-check", size = 22.dp, tint = palette.online)
                        Text(if (m.servers) tr("Your servers are on the TV") else tr("%@ is on the TV", title ?: ""), fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
                row { NoteRow(if (m.servers) tr("Choose a PIN on the TV now. Anyone can look at the servers there; changing something asks for it.") else tr("Press Connect on the TV. The first time, Android asks there whether VPN Sync may set up a VPN.")) }
            }
            return@Column
        }
        if (m.choosing) FormSection(header = tr("What to send")) {
            row { MenuPicker(tr("Send"), listOf(false to tr("A device's profile"), true to tr("Servers to manage")), m.servers) { m.send(it) } }
        }
        if (m.servers) FormSection(
            header = tr("Servers"),
            footer = tr("The TV gets their keys, to show how they are and to pause devices, restart and update. They take the place of the servers that are on it. One that's reached through another brings that one along."),
        ) {
            for (s in m.store.servers) row {
                val on = s.name in m.going
                Row(
                    RowPadding.fillMaxWidth().toggleable(on, enabled = !m.working, role = Role.Checkbox) { m.toggle(s.name) }.testTag("tv-pick-${s.name}"),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) { Checkbox(on, null, enabled = !m.working); Text(s.name, fontSize = 16.sp) }
            }
        }
        if (m.choosing && !m.servers) FormSection(header = tr("Whose profile")) {
            if (m.store.servers.size > 1) row { MenuPicker(tr("Server"), m.store.servers.map { it.name to it.name }, m.server) { m.choose(it) } }
            if (m.devices.isEmpty()) row { ProgressRow(tr("Asking %@…", m.server)) }
            else row {
                MenuPicker<String?>(tr("Device"), listOfNotNull(if (d == null) null to tr("Choose…") else null) + m.devices.map { it to (live?.title(it) ?: it) }, d) { it?.let(m::pick) }
            }
        }
        if (!m.servers && m.choices.isNotEmpty()) FormSection(header = tr("Connect with")) {
            for (type in m.choices) row { TypeChoice(type, type == m.type, "tv-send-type-${type.id}", enabled = !m.working) { m.useType(type) } }
        }
        FormSection(
            header = if (m.choosing || m.servers) tr("The TV") else tr("%@ on %@", title ?: "", m.server),
            footer = if (m.servers) tr("On the TV, open VPN Sync and choose Add from Phone or Computer. It shows both. Send only to your own TV: whoever has these keys controls your servers.")
            else tr("On the TV, open VPN Sync and choose Add from Phone or Computer. It shows both. Send only to your own TV: the profile is a key to your VPN."),
        ) {
            row { RowTextField(m.at, { m.at = it }, tr("Address, like %@", "192.168.1.20:47800"), RowPadding.fillMaxWidth().testTag("tv-send-at"), enabled = !m.working, description = tr("Address on the TV")) }
            if (m.addressProblem) row { NoteRow(tr("That isn't an address on a home network."), palette.warning) }
            row { RowTextField(m.code, { m.code = it.uppercase() }, tr("Code, like %@", "7K2M-9QXA-4TBE"), RowPadding.fillMaxWidth().testTag("tv-send-code"), enabled = !m.working, description = tr("Code on the TV")) }
        }
        if (!m.servers && d != null && m.type == LinkType.WireGuard && live?.wgOnline(d) == true) FormSection {
            row { NoteRow(tr("%@ is connected with WireGuard right now. If that isn't this TV, send another device's profile: two can't use one at the same time.", title ?: d), palette.warning) }
        }
        FormError(m.error)
        Button({ m.go() }, Modifier.fillMaxWidth().padding(top = 18.dp).heightIn(min = 46.dp).testTag("tv-send-go"), enabled = m.ready, colors = mainButtonColors()) {
            if (m.working) Spinner() else Text(tr("Send"), fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}
