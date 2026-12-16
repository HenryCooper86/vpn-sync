package local.vpnsync.ui.server

// The server's own alerts (vpn-notify): ntfy, Telegram or a webhook, a heartbeat, a test, off. What's typed is kept by the
// sheet only: addresses, tokens and the heartbeat are cleared when it closes and as soon as they're sent.

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import local.vpnsync.Strings
import local.vpnsync.model.AlertsSetup
import local.vpnsync.store.CareResult
import local.vpnsync.store.ServerCare
import local.vpnsync.store.Store
import local.vpnsync.store.launchCareWork
import local.vpnsync.tr
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.ActionRow
import local.vpnsync.ui.devices.FormSection
import local.vpnsync.ui.devices.ProgressRow
import local.vpnsync.ui.devices.RowPadding
import local.vpnsync.ui.devices.Segments
import local.vpnsync.ui.devices.ValueRow
import local.vpnsync.ui.palette

internal class AlertsModel(val sheets: Sheets, val store: Store, val server: String, val care: ServerCare) {
    var kind by mutableStateOf(AlertsSetup.Kind.ntfy)
    var address by mutableStateOf("")
    var token by mutableStateOf("")
    var chat by mutableStateOf("")
    var beat by mutableStateOf("")
    var lang by mutableStateOf(AlertsSetup.language(if (Strings.chinese) "zh-Hans" else "en"))
    var working by mutableStateOf(false)
    var message by mutableStateOf<CareResult?>(null)

    val ready: Boolean get() = AlertsSetup.ready(kind, address, token, chat)

    /** None of it is kept. */
    fun clear() { address = ""; token = ""; chat = ""; beat = "" }

    fun pick(k: AlertsSetup.Kind) { kind = k; token = ""; message = null }

    fun load() { store.launchCareWork { if (care.alerts == null) care.loadAlerts(server, store) } }

    private fun run(what: suspend () -> Unit) {
        if (working) return
        working = true; message = null
        store.launchCareWork { try { what() } finally { working = false } }
    }

    fun save() = run {
        val r = care.setUpAlerts(kind, address, token, chat, lang, server, store)
        if (r.ok || care.alerts?.isOn == true) { token = ""; address = ""; chat = "" }
        message = r
    }
    fun test() = run { message = care.testAlerts(server, store) }
    fun offAsks() {
        if (working) return
        sheets.confirm(tr("Turn off alerts from %@?", server), tr("The server forgets the address. To turn them on again, enter it again."), confirm = tr("Turn Off")) { off() }
    }
    private fun off() = run { care.turnOffAlerts(server, store)?.let { message = CareResult(it, false) } }
    fun startBeat() = run {
        val e = care.setHeartbeat(beat, server, store)
        if (e != null) message = CareResult(e, false) else beat = ""
    }
    fun stopBeat() = run { care.setHeartbeat(null, server, store)?.let { message = CareResult(it, false) } }
}

internal fun openAlerts(sheets: Sheets, store: Store, server: String, care: ServerCare) {
    val m = AlertsModel(sheets, store, server, care)
    sheets.show(tr("Server Alerts"), onClose = { m.clear() }) { AlertsContent(m) }
}

private fun about(k: AlertsSetup.Kind): String = when (k) {
    AlertsSetup.Kind.ntfy -> tr("Install the ntfy app and subscribe to a topic with a name nobody can guess: anyone who knows it can read it.")
    AlertsSetup.Kind.telegram -> tr("Make a bot with @BotFather and send it a message first, or it can't write to you.")
    AlertsSetup.Kind.webhook -> tr("Gets a POST with JSON. Slack and Discord webhook addresses work.")
}

@Composable
internal fun AlertsContent(m: AlertsModel) {
    val care = m.care
    LaunchedEffect(Unit) { m.load() }
    val a = care.alerts
    val busy = m.working
    Column(Modifier.fillMaxWidth()) {
        FormSection(footer = tr("A server can message you by itself, also while this device is off: when a VPN stops working, the server restarts or gets a new IP, memory or disk passes 90%, or a device reaches its limit or last day. The messages name the server and the device, and go through the service you choose.")) {
            if (a != null) {
                if (a.isOn) {
                    row { ValueRow(tr("On"), a.kindName) }
                    a.error?.let { e -> row { NoteText(tr("The last message couldn't be sent: %@", e), palette.danger) } }
                    row { ActionRow(tr("Send a Test"), enabled = !busy) { m.test() } }
                    row { ActionRow(tr("Turn Off…"), destructive = true, enabled = !busy) { m.offAsks() } }
                } else row { NoteText(tr("Off"), androidx.compose.material3.MaterialTheme.colorScheme.onSurfaceVariant) }
            } else if (care.alertsNote != null) row { NoteText(care.alertsNote ?: "", palette.danger) }
            else row { ProgressRow(tr("Checking %@…", m.server)) }
        }
        if (a != null) {
            FormSection(
                header = if (a.isOn) tr("Replace") else tr("Set up"),
                footer = about(m.kind) + " " + tr("Kept on the server, readable by root. It's not kept on this device and can't be shown again."),
            ) {
                row {
                    Segments(listOf(AlertsSetup.Kind.ntfy to "ntfy", AlertsSetup.Kind.telegram to "Telegram", AlertsSetup.Kind.webhook to tr("Webhook")),
                        m.kind, enabled = !busy, modifier = RowPadding.fillMaxWidth()) { m.pick(it) }
                }
                when (m.kind) {
                    AlertsSetup.Kind.ntfy -> {
                        row { CareField(m.address, { m.address = it }, "https://ntfy.sh/your-topic", "alerts-address", enabled = !busy, url = true) }
                        row { CareField(m.token, { m.token = it }, tr("Access token (if it needs one)"), "alerts-token", enabled = !busy, secret = true) }
                    }
                    AlertsSetup.Kind.telegram -> {
                        row { CareField(m.token, { m.token = it }, tr("Bot token"), "alerts-token", enabled = !busy, secret = true) }
                        row { CareField(m.chat, { m.chat = it }, tr("Chat ID"), "alerts-chat", enabled = !busy) }
                    }
                    AlertsSetup.Kind.webhook -> row { CareField(m.address, { m.address = it }, "https://", "alerts-address", enabled = !busy, url = true) }
                }
                row {
                    Segments(listOf("en" to "English", "zh-Hans" to "简体中文"), m.lang, enabled = !busy, modifier = RowPadding.fillMaxWidth()) { m.lang = it }
                }
                row { ActionRow(tr("Save and Send a Test"), enabled = m.ready && !busy) { m.save() } }
            }
            FormSection(
                header = tr("Heartbeat"),
                footer = tr("%@ fetches an address every 5 minutes. A service such as healthchecks.io, or an Uptime Kuma push monitor, tells you when the pings stop, also when %@ is down. This works without alerts being set up.", m.server, m.server),
            ) {
                a.heartbeat?.let { host ->
                    row { ValueRow(tr("Sending to"), host) }
                    a.heartbeatError?.let { e -> row { NoteText(tr("The last heartbeat couldn't be sent: %@", e), palette.danger) } }
                }
                row { CareField(m.beat, { m.beat = it }, "https://hc-ping.com/…", "alerts-beat", enabled = !busy, secret = true, url = true) }
                row { ActionRow(if (a.heartbeat == null) tr("Start Heartbeat") else tr("Replace Heartbeat"), enabled = AlertsSetup.heartbeat(m.beat) != null && !busy) { m.startBeat() } }
                if (a.heartbeat != null) row { ActionRow(tr("Stop Heartbeat"), destructive = true, enabled = !busy) { m.stopBeat() } }
            }
        }
        if (busy) FormSection { row { ProgressRow(tr("Working on %@…", m.server)) } }
        m.message?.let { r -> NoteText(r.text, if (r.ok) palette.online else palette.danger) }
    }
}
