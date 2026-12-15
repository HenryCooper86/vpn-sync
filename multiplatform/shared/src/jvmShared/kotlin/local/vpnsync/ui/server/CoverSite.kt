package local.vpnsync.ui.server

// Reality's cover site (the iPhone's sheet): `vpn-reality sites` tries candidates from the server and says how each
// did; "Use This" asks, then `vpn-reality set --sni HOST`. In the Ports card, next to Reality's port.

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import local.vpnsync.model.CoverSite
import local.vpnsync.model.CoverSites
import local.vpnsync.model.answerLost
import local.vpnsync.model.shellQuoted
import local.vpnsync.store.Store
import local.vpnsync.store.said
import local.vpnsync.tr
import local.vpnsync.ui.Pill
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.devices.FormError
import local.vpnsync.ui.devices.FormSection
import local.vpnsync.ui.devices.ProgressRow
import local.vpnsync.ui.devices.RowPadding
import local.vpnsync.ui.devices.launchWork
import local.vpnsync.ui.palette

/** What the sheet shows and does. Keeps no state outside itself: the server is asked each time the sheet opens. */
internal class CoverSiteModel(val sheets: Sheets, val store: Store, val server: String) {
    var found by mutableStateOf<CoverSites?>(null)
    var trying by mutableStateOf(false)
    var working by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    /** The site Reality is set to, as the server last said. */
    val current: String? get() = found?.current

    /** Tries the sites from the server (up to half a minute); [only]: just these, plus the current one. */
    suspend fun load(only: String = "") {
        trying = true; error = null
        try {
            val r = CoverSites.parse(store.newTool(server, "vpn-reality", "sites", if (only.isEmpty()) "" else shellQuoted(only), timeout = 90))
            if (r == null) error = tr("No answer") else found = r
        } catch (e: CancellationException) { throw e } catch (e: Exception) { error = said(e) }
        finally { trying = false }
    }

    /** Reads again after a change; the change stands if this can't be read (the list keeps the new "Now"). */
    private suspend fun reload() {
        val kept = found
        load()
        if (error != null && kept != null) { found = kept; error = null }
    }

    /** Asks first: Reality restarts. */
    fun ask(host: String) {
        if (working || trying) return
        sheets.confirm(
            tr("Use %@ as Reality's cover site?", host),
            tr("Reality restarts, so devices on it reconnect. Devices with a subscription get the change at their next refresh; a vless link or QR code given out by hand has to be given again."),
            confirm = tr("Use This"), destructive = false,
        ) { use(host) }
    }

    private fun use(host: String) {
        working = true; error = null
        store.launchWork {
            try {
                try {
                    store.newTool(server, "vpn-reality", "set", "--sni ${shellQuoted(host)}", timeout = 120)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    // with its answer lost it may have changed all the same: the server says so once it's done with it
                    if (!answerLost(e)) throw e
                    store.waitForTools(server, 60)
                    load()
                    if (current != host) { error = said(e); return@launchWork }
                    return@launchWork
                }
                // changed: "Now" moves at once, so a reading that fails after this doesn't look like the change failed
                found = found?.let { f -> f.copy(current = host) }
                reload()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = said(e)
            } finally { working = false }
        }
    }
}

/** In the Ports card, under the dots: the way into the cover-site sheet. */
@Composable
internal fun CoverSiteRow(store: Store, server: String) {
    val sheets = local.vpnsync.ui.LocalSheets.current
    CardDivider()
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(tr("Reality's Cover Site"), fontSize = 15.sp, fontWeight = FontWeight.Medium, modifier = Modifier.weight(1f))
        LinkButton(tr("Find a Better Site…")) { openCoverSite(sheets, store, server) }
    }
}

fun openCoverSite(sheets: Sheets, store: Store, server: String) {
    val m = CoverSiteModel(sheets, store, server)
    sheets.show(tr("Reality's Cover Site")) { CoverSiteContent(m) }
}

@Composable
private fun CoverSiteContent(m: CoverSiteModel) {
    LaunchedEffect(Unit) { m.load() }
    val found = m.found
    Column(Modifier.fillMaxWidth()) {
        Text(
            tr("Reality looks like a visit to the site it's set to. These were tried from %@ just now: a good one answers with TLS 1.3 and HTTP/2, and quickly. The fastest is usually best.", m.server),
            fontSize = 14.sp, color = secondaryColor,
        )
        if (m.trying) FormSection { row { ProgressRow(tr("Trying sites from %@…", m.server)) } }
        if (found != null) {
            // the current one may be missing from the tries (an older list); it is still the one in use
            FormSection {
                for (s in found.sites) row { SiteRow(s, s.host == found.current, !m.working && !m.trying) { m.ask(s.host) } }
            }
        }
        FormError(m.error)
    }
}

@Composable
private fun SiteRow(s: CoverSite, now: Boolean, enabled: Boolean, onUse: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 48.dp).then(RowPadding).semantics(mergeDescendants = true) {},
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(s.host, fontSize = 15.sp, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Medium, modifier = Modifier.weight(1f, fill = false))
                if (now) Pill { Text(tr("Now"), fontSize = 11.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.primary) }
            }
            if (s.good) { if (s.ms != null) Text(tr("%lld ms", s.ms), fontSize = 12.sp, color = secondaryColor) }
            else Text(listOfNotNull(s.reason, s.ms?.let { tr("%lld ms", it) }).joinToString(" · "), fontSize = 12.sp, color = palette.warning)
        }
        if (s.good && !now) LinkButton(tr("Use This"), enabled = enabled, onClick = onUse)
    }
}
