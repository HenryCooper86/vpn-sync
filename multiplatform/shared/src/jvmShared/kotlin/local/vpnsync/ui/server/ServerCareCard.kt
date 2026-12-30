package local.vpnsync.ui.server

// The "Server care" card on a server's page (ServerCareViews.swift) and the sheets it opens: the security audit and dynamic
// DNS (privacy, whose other tab the audit is, in PrivacySheet.kt; alerts and the backup in ServerAlertsSheet.kt and
// BackupSheet.kt, Reach Home in HomeSheet.kt, AmneziaWG's
// disguise in DisguiseSheet.kt), and the overage guard's switch in the data
// allowance card (OverageGuard.kt). What they do is in store/ServerCare.kt.

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import local.vpnsync.model.AuditFinding
import local.vpnsync.model.DynamicDNS
import local.vpnsync.model.SecurityAudit
import local.vpnsync.model.ServerHome
import local.vpnsync.model.sentences
import local.vpnsync.store.ServerCare
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.store.launchCareWork
import local.vpnsync.tr
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.ActionRow
import local.vpnsync.ui.devices.FormError
import local.vpnsync.ui.devices.FormSection
import local.vpnsync.ui.devices.MenuPicker
import local.vpnsync.ui.devices.ProgressRow
import local.vpnsync.ui.devices.RowPadding
import local.vpnsync.ui.devices.ValueRow
import local.vpnsync.ui.palette

/** Which sheet a row of the card opens. */
internal enum class CareSheet { privacy, home, disguise, alerts, ddns, backup }

/** The page's card: one row for each, with where it stands. */
@Composable
internal fun ServerCareCard(store: Store, server: String, live: ServerLive, care: ServerCare, busy: Boolean) {
    val sheets = LocalSheets.current
    val p = palette
    InfoCard {
        CardTitle("shield-check", tr("Server care"))
        CareRow(
            tr("Privacy & Protection"), care.auditNote ?: care.findings?.let { SecurityAudit.summary(it) } ?: tr("What devices can reach, and what is kept about them."),
            if (care.auditNote != null || SecurityAudit.problems(care.findings ?: emptyList()) > 0) p.warning else secondaryColor,
            tr("Manage…"), !busy, "care-privacy",
        ) { openCare(CareSheet.privacy, sheets, store, server, live, care) }
        CardDivider()
        CareRow(
            tr("Reach Home"), care.home?.takeIf { it.state != ServerHome.State.off }?.headline ?: tr("Your files, printer and cameras, from anywhere"),
            if (care.home?.state == ServerHome.State.lost) p.warning else secondaryColor,
            if (care.home?.state == ServerHome.State.off) tr("Set Up…") else tr("Manage…"), !busy, "care-home",
        ) { openCare(CareSheet.home, sheets, store, server, live, care) }
        CardDivider()
        // only where there is AmneziaWG (the made-up servers always show it)
        val amnezia = store.demo || live.addons.any { it.id == "amneziawg" }
        LaunchedEffect(amnezia, live.link == ServerLive.Link.Live) {
            if (amnezia && live.link == ServerLive.Link.Live) care.loadDisguise(server, store)
        }
        if (amnezia) {
            CareRow(
                tr("Stronger Disguise"),
                care.disguiseNote ?: care.disguise?.let { tr("%lld of %lld devices use the stronger one", it.stronger, it.devices.size) }
                    ?: tr("Harder for a network to recognise and block."),
                if (care.disguiseNote == null) secondaryColor else p.warning,
                tr("Manage…"), !busy, "care-disguise",
            ) { openCare(CareSheet.disguise, sheets, store, server, live, care) }
            CardDivider()
        }
        CareRow(
            tr("Server alerts"), care.alertsNote ?: care.alerts?.summary ?: tr("Messages you when something goes wrong, also while this device is off."),
            if (care.alertsNote == null) secondaryColor else p.warning,
            if (care.alerts?.isOn == true) tr("Manage…") else tr("Set Up…"), !busy, "care-alerts",
        ) { openCare(CareSheet.alerts, sheets, store, server, live, care) }
        CardDivider()
        CareRow(
            tr("Dynamic DNS"), ddnsText(care), if (care.ddnsNote == null) secondaryColor else p.warning,
            if (care.ddnsNow == null) tr("Set Up…") else tr("Manage…"), !busy, "care-ddns",
        ) { openCare(CareSheet.ddns, sheets, store, server, live, care) }
        // (a backup is a file to put away safely, and a TV has no place for one)
        if (!store.platform.tv) {
            CardDivider()
            CareRow(
                tr("Backup"), tr("An encrypted copy of the server's keys and devices, to keep in a safe place."), secondaryColor,
                tr("Back Up…"), !busy, "care-backup",
            ) { openCare(CareSheet.backup, sheets, store, server, live, care) }
        }
    }
}

internal fun ddnsText(care: ServerCare): String {
    care.ddnsNote?.let { return it }
    care.ddnsNow?.let { d -> return if (d.allGood) tr("%@ leads to this server.", d.name) else tr("%@ needs a look.", d.name) }
    return if (care.ddnsKnown) tr("Off: profiles and links have the server's IP.") else tr("A name that follows the server's IP, if it changes.")
}

internal fun openCare(which: CareSheet, sheets: Sheets, store: Store, server: String, live: ServerLive, care: ServerCare) = when (which) {
    CareSheet.privacy -> openPrivacy(sheets, store, server, care)
    CareSheet.home -> openHome(sheets, store, server, care, live)
    CareSheet.disguise -> openDisguise(sheets, store, server, care, live)
    CareSheet.alerts -> openAlerts(sheets, store, server, care)
    CareSheet.ddns -> openDynamicDNS(sheets, store, server, care, live)
    CareSheet.backup -> openBackup(sheets, store, server, care)
}

@Composable
private fun CareRow(title: String, detail: String, tint: Color, button: String, enabled: Boolean, tag: String, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, fontSize = 15.sp, fontWeight = FontWeight.Medium)
            Text(detail, fontSize = 12.sp, color = tint)
        }
        LinkButton(button, enabled = enabled, modifier = Modifier.testTag(tag), onClick = onClick)
    }
}

// MARK: fields (the secret ones show dots, and are for the one sheet that holds them)

/** A text field in a row. [secret]: dots, no suggestions. */
@Composable
internal fun CareField(value: String, onChange: (String) -> Unit, placeholder: String, tag: String, enabled: Boolean = true, secret: Boolean = false, url: Boolean = false) {
    Box(RowPadding.fillMaxWidth(), contentAlignment = Alignment.CenterStart) {
        BasicTextField(
            value, onChange, enabled = enabled, singleLine = true,
            textStyle = TextStyle(fontSize = 16.sp, color = MaterialTheme.colorScheme.onSurface),
            cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
            visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
            keyboardOptions = KeyboardOptions(
                keyboardType = if (secret) KeyboardType.Password else if (url) KeyboardType.Uri else KeyboardType.Text,
                capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false,
            ),
            modifier = Modifier.fillMaxWidth().testTag(tag),
        )
        if (value.isEmpty()) Text(placeholder, fontSize = 16.sp, color = MaterialTheme.colorScheme.outline)
    }
}

@Composable
internal fun NoteText(text: String, color: Color) {
    Text(text, fontSize = 14.sp, color = color, modifier = RowPadding.fillMaxWidth())
}

// MARK: security audit

/** What the Security tab shows and does. */
internal class AuditModel(val sheets: Sheets, val store: Store, val server: String, val care: ServerCare) {
    var fixing by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    fun check() { error = null; store.launchCareWork { care.audit(server, store) } }

    /** Asks first: it changes the server. */
    fun ask() {
        if (fixing || care.auditing) return
        sheets.confirm(
            tr("Apply safe hardening to %@?", server),
            tr("This tightens the permissions on the server's secret files, turns off MPTCP in the kernel (no VPN here needs it; Reality and the add-ons may restart for a moment), and turns off SSH password login, but only if a key login exists. Nothing else changes."),
            confirm = tr("Apply"), destructive = false,
        ) { fix() }
    }

    private fun fix() {
        fixing = true; error = null
        store.launchChange {
            try { error = care.audit(server, store, harden = true) } finally { fixing = false }
        }
    }
}

@Composable
internal fun AuditContent(m: AuditModel) {
    val care = m.care
    LaunchedEffect(Unit) { if (care.findings == null) m.check() }
    val findings = care.findings
    Column(Modifier.fillMaxWidth()) {
        FormSection(footer = tr("Checks SSH hardening, fail2ban, automatic updates, file permissions, key age, and listening ports.")) {
            if (care.auditing && findings == null || m.fixing) row { ProgressRow(if (m.fixing) tr("Hardening %@…", m.server) else tr("Auditing %@…", m.server)) }
            if (findings != null && !m.fixing) for (f in findings) row { FindingRow(f) }
            row { ActionRow(tr("Check Again"), enabled = !care.auditing && !m.fixing) { m.check() } }
        }
        FormError(m.error ?: care.auditNote)
        if (findings != null && SecurityAudit.problems(findings) > 0 && !m.fixing) {
            FormSection(footer = tr("Tightens the permissions of the secret files, turns off SSH password login (only when a key login exists) and MPTCP. Nothing is changed that could lock you out.")) {
                row { ActionRow(tr("Apply Safe Hardening"), enabled = !care.auditing) { m.ask() } }
            }
        }
    }
}

@Composable
private fun FindingRow(f: AuditFinding) {
    val p = palette
    Row(RowPadding.fillMaxWidth(), verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        val (icon, tint, label) = when (f.level) {
            AuditFinding.Level.ok -> Triple("checkmark.circle", p.online, tr("OK"))
            AuditFinding.Level.fail -> Triple("xmark.octagon", p.danger, tr("Problem"))
            AuditFinding.Level.warn -> Triple("exclamationmark.triangle", p.warning, tr("Warning"))
        }
        LucideIcon(icon, size = 18.dp, tint = tint, label = label, modifier = Modifier.padding(top = 1.dp))
        Text(f.text, fontSize = 14.sp, modifier = Modifier.weight(1f))
    }
}

// MARK: dynamic DNS

/** What the dynamic DNS sheet holds: what's typed (the token is cleared as soon as it's sent, and when the sheet closes) and the work. */
internal class DDNSModel(val sheets: Sheets, val store: Store, val server: String, val care: ServerCare, val live: ServerLive?) {
    var provider by mutableStateOf(DynamicDNS.Provider.duckdns)
    var name by mutableStateOf("")
    var token by mutableStateOf("")
    var working by mutableStateOf<String?>(null)
    var error by mutableStateOf<String?>(null)

    /** A name of the owner's own is nobody else's to change: there is no token to ask for. */
    val needsToken: Boolean get() = provider != DynamicDNS.Provider.own
    val typed: Boolean get() = DynamicDNS.validName(name, provider) && (!needsToken || DynamicDNS.tokenInput(token) != null)

    fun clear() { token = ""; name = "" }

    fun load() { store.launchCareWork { if (!care.ddnsKnown) care.loadDDNS(server, store) } }

    fun turnOffAsks() {
        if (working != null) return
        var said = tr("Profiles and links have the server's IP again. The name is left where it points.")
        care.ddnsNow?.let { d -> if (hasPocketID) said = sentences(said, DynamicDNS.pocketIDWarning(d.name)) }
        sheets.confirm(tr("Turn off dynamic DNS?"), said, confirm = tr("Turn Off")) { set(null) }
    }

    private val hasPocketID: Boolean get() = live?.addons?.any { it.id == "pocketid" } == true

    /** Turns it on with the name typed. Pocket ID keeps its own name while dynamic DNS is off: another one is asked about first. */
    fun use() {
        if (working != null) return
        val p = provider
        if (!hasPocketID) return set(p)
        val new = DynamicDNS.fullName(name, p)
        working = tr("Checking %@…", server)
        store.launchCareWork {
            val pocket = try {
                DynamicDNS.pocketIDName(store.run(server, DynamicDNS.pocketIDNameCommand, timeout = 60).text)
            } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
            working = null
            if (pocket == null || pocket == new) set(p)
            else sheets.confirm(tr("Use %@?", new), DynamicDNS.pocketIDWarning(pocket), confirm = tr("Use This Name")) { set(p) }
        }
    }

    fun set(p: DynamicDNS.Provider?) {
        if (working != null) return
        working = if (p == null) tr("Turning off dynamic DNS…") else tr("Turning on dynamic DNS… This can take a few minutes.")
        error = null
        val n = name
        val t = token
        store.launchChange {
            try {
                error = care.setDDNS(p, n, t, server, store) { live?.check() }
                token = ""
                if (error == null) name = ""
            } finally { working = null }
        }
    }
}

internal fun openDynamicDNS(sheets: Sheets, store: Store, server: String, care: ServerCare, live: ServerLive?) {
    val m = DDNSModel(sheets, store, server, care, live)
    sheets.show(tr("Dynamic DNS"), onClose = { m.clear() }) { DynamicDNSContent(m) }
}

@Composable
internal fun DynamicDNSContent(m: DDNSModel) {
    val care = m.care
    LaunchedEffect(Unit) { m.load() }
    val busy = m.working != null
    Column(Modifier.fillMaxWidth()) {
        val d = care.ddnsNow
        if (d != null) {
            // (nothing moves a name of the owner's own to a new address)
            val footer = if (d.provider == DynamicDNS.Provider.own.raw) DynamicDNS.ownExplanation
                else tr("Without a static IP the server gets a new address when it starts. Dynamic DNS moves %@ to it, so devices whose profiles have that name follow by themselves.", d.name)
            FormSection(footer = footer) {
                row { ValueRow(d.providerName, d.name) }
                row { NoteText(d.statusText, if (d.allGood) MaterialTheme.colorScheme.onSurfaceVariant else palette.warning) }
                row { ActionRow(tr("Turn Off Dynamic DNS…"), destructive = true, enabled = !busy) { m.turnOffAsks() } }
            }
        } else if (care.ddnsKnown) {
            FormSection(
                header = tr("Set up"),
                footer = when (m.provider) {
                    DynamicDNS.Provider.duckdns -> tr("A free name from duckdns.org, and the token of that account. On some networks in China duckdns.org names don't always resolve; a domain of your own works better.")
                    DynamicDNS.Provider.cloudflare -> tr("A name in a domain of yours on Cloudflare, and an API token that may edit its DNS (Zone → DNS → Edit).")
                    DynamicDNS.Provider.own -> DynamicDNS.ownExplanation
                } + if (m.needsToken) " " + tr("The token goes to %@ and is kept there, readable by root. It's not kept on this device and can't be shown again.", m.server) else "",
            ) {
                // (a menu: three segments cut "Your own name" off on a phone)
                row { MenuPicker(tr("Service"), DynamicDNS.Provider.entries.map { it to it.label }, m.provider) { if (!busy) m.provider = it } }
                row { CareField(m.name, { m.name = it }, if (m.provider == DynamicDNS.Provider.duckdns) "mytokyo" else "vpn.example.com", "ddns-name", enabled = !busy, url = true) }
                if (m.needsToken) row { CareField(m.token, { m.token = it }, tr("Dynamic DNS token"), "ddns-token", enabled = !busy, secret = true) }
                row { ActionRow(tr("Use This Name"), enabled = m.typed && !busy) { m.use() } }
            }
        } else if (care.ddnsNote != null) {
            FormSection { row { NoteText(care.ddnsNote ?: "", palette.danger) } }
        } else FormSection { row { ProgressRow(tr("Checking %@…", m.server)) } }
        m.working?.let { w -> FormSection { row { ProgressRow(w) } } }
        FormError(m.error)
    }
}
