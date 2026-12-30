package local.vpnsync.ui.settings

// Settings (SettingsView.swift): the servers and ways to get them in (import, by hand, this computer's vpn-sync,
// export), provider keys and tokens, the app lock, the warning level, speed units and the language. Also the
// passphrase sheet for an opened .vpnsync file, the first-run screen and the lock.

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.BiasAlignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.PointerId
import androidx.compose.ui.input.pointer.changedToDownIgnoreConsumed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import local.vpnsync.Strings
import local.vpnsync.cloud.CloudProvider
import local.vpnsync.platform.AppInfo
import local.vpnsync.platform.Platforms
import local.vpnsync.store.Store
import local.vpnsync.store.awsKey
import local.vpnsync.store.hasToken
import local.vpnsync.store.onComputer
import local.vpnsync.store.openImport
import local.vpnsync.store.pickImport
import local.vpnsync.store.remove
import local.vpnsync.store.removeLightsailKey
import local.vpnsync.store.removeToken
import local.vpnsync.store.said
import local.vpnsync.store.setCheckNewVersions
import local.vpnsync.tr
import local.vpnsync.ui.BackPress
import local.vpnsync.ui.Card
import local.vpnsync.ui.LocalSheets
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Sheet
import local.vpnsync.ui.SheetAction
import local.vpnsync.ui.Sheets
import local.vpnsync.ui.Switch
import local.vpnsync.ui.mainButtonColors
import local.vpnsync.ui.palette
import local.vpnsync.ui.devices.openServersToTv
import local.vpnsync.ui.segmentColors
import local.vpnsync.ui.servers.Backdrop

// MARK: Settings

/** Settings, as a sheet. */
fun openSettings(sheets: Sheets, store: Store) {
    // (a menu or a shortcut asks again while it's open)
    if (sheets.stack.any { it.id == "settings" }) return
    sheets.show(tr("Settings"), id = "settings") { SettingsContent(store) }
}

/** Asks for a .vpnsync file; the passphrase sheet follows (the app root opens it when store.pendingImport is set). */
/** Import Servers…: the file picker, then the passphrase sheet (also the desktop's File menu). */
fun pickServersFile(store: Store) {
    store.scope.launch {
        try { store.pickImport() } catch (e: CancellationException) { throw e } catch (e: Exception) { store.show(said(e)) }
    }
}

/** Whether this computer's own vpn-sync can be read (the desktop's Main sets [LocalImport.scan]). */
internal fun Store.hasLocalVpnSync(): Boolean = platform.os != "android" && LocalImport.scan != null

@Composable
internal fun SettingsContent(store: Store) {
    run {
        val sheets = LocalSheets.current
        Column {
            // (the TV gets its servers sent, has its PIN instead of the lock, and its own Update button)
            val tv = store.platform.tv
            if (!tv) ServersSection(store, sheets)
            if (store.awsKey != null) {
                Section(
                    "Lightsail",
                    footer = tr("Imported with the servers, for stopping and starting them. It's kept in this device's secure storage."),
                ) {
                    SettingsRow(
                        tr("Remove Lightsail Key…"), icon = "trash", tint = palette.danger, titleColor = palette.danger,
                        onClick = {
                            sheets.confirm(
                                tr("Remove the Lightsail key from this device?"),
                                tr("This device can't stop and start servers or read their data allowance until you import the key again. The key itself keeps working; delete it in AWS if it shouldn't."),
                                confirm = tr("Remove Key"),
                            ) { store.removeLightsailKey(); store.show(tr("Key removed from this device.")) }
                        },
                    )
                }
            }
            for (p in CloudProvider.withTokens.filter { store.hasToken(it) }) {
                Section(p.label, footer = tr("Imported with the servers, for stopping and starting them. It's kept in this device's secure storage.")) {
                    SettingsRow(
                        if (p.isKeyed) tr("Remove %@ Key…", p.label) else tr("Remove %@ Token…", p.label), icon = "trash", tint = palette.danger, titleColor = palette.danger,
                        onClick = {
                            sheets.confirm(
                                if (p.isKeyed) tr("Remove the %@ key from this device?", p.label) else tr("Remove the %@ token from this device?", p.label),
                                if (p.isKeyed) tr("This device can't stop and start %@ servers or read their data allowance until you import the key again. The key itself keeps working; delete it at %@ if it shouldn't.", p.label, p.label)
                                else tr("This device can't stop and start %@ servers or read their data allowance until you import the token again. The token itself keeps working; delete it at %@ if it shouldn't.", p.label, p.label),
                                confirm = if (p.isKeyed) tr("Remove Key") else tr("Remove Token"),
                            ) { store.removeToken(p); store.show(if (p.isKeyed) tr("Key removed from this device.") else tr("Token removed from this device.")) }
                        },
                    )
                }
            }
            if (!tv) LockSection(store)
            Section(tr("Usage limits")) {
                ChoiceRow(tr("Warn at")) {
                    Choices(listOf(0, 50, 70, 80, 90), store.warnAt, { if (it == 0) tr("Off") else "$it%" }) { store.warnAt = it }
                }
            }
            Section(tr("Display")) {
                ChoiceRow(tr("Speed units")) {
                    Choices(listOf("bytes", "bits"), store.rateUnit, { if (it == "bytes") "MB/s" else "Mbit/s" }) { store.rateUnit = it }
                }
                RowDivider()
                ChoiceRow(tr("Language")) {
                    Choices(Strings.Language.entries, store.language, {
                        when (it) { Strings.Language.System -> tr("System"); Strings.Language.English -> "English"; Strings.Language.Chinese -> "中文" }
                    }) { store.language = it }
                }
            }
            if (!tv) Section(footer = tr("Once a day, while VPN Sync is open, it asks GitHub for the number of the newest release. Nothing else is sent. Off: it never asks.")) {
                SettingsRow(tr("Check for new versions"), icon = "arrow.up", trailing = {
                    Switch(store.checkNewVersions, { store.setCheckNewVersions(it) })
                })
            }
            if (!tv) Section {
                // (a page of the website: the mark at its end says it opens outside the app)
                SettingsRow(tr("Privacy"), icon = "shield-check", onClick = { store.platform.openUrl(websiteUrl("privacy/")) }, trailing = {
                    LucideIcon("external-link", size = 16.dp, tint = MaterialTheme.colorScheme.outline)
                })
                if (store.platform.os == "android") {
                    RowDivider()
                    LicencesRow(sheets)
                }
            }
            // (the TV has no Privacy row: there's no browser to open it in)
            if (tv) Section { LicencesRow(sheets) }
            if (AppInfo.version.isNotEmpty()) Section {
                SettingsRow(tr("Version"), icon = "info.circle", trailing = { Text(AppInfo.version, color = MaterialTheme.colorScheme.onSurfaceVariant) })
            }
        }
    }
}

/** The licences of what's inside the Android apps' VPN connection (the desktop apps don't have it). */
@Composable
private fun LicencesRow(sheets: Sheets) = SettingsRow(tr("Licences"), icon = "file-text", onClick = { openLicences(sheets) })

@Composable
private fun ServersSection(store: Store, sheets: Sheets) {
    Section(
        tr("Servers"),
        footer = tr("Import a .vpnsync file from the Mac or another VPN Sync app, or add a server by hand. Importing again updates the servers."),
    ) {
        for (s in store.servers) {
            SettingsRow(
                s.name, subtitle = "${s.user}@${s.address}" + (s.jump?.let { tr(", through %@", it) } ?: ""), icon = "server.rack",
                trailing = { TrailingIconButton("trash", tr("Remove"), palette.danger) { askRemove(sheets, store, s.name) } },
            )
            RowDivider()
        }
        SettingsRow(tr("Import Servers…"), icon = "square.and.arrow.down", onClick = { pickServersFile(store) })
        RowDivider()
        SettingsRow(tr("Add Server…"), icon = "plus", onClick = { openAddServer(sheets, store) })
        if (store.hasLocalVpnSync()) {
            RowDivider()
            SettingsRow(tr("This Computer's vpn-sync…"), icon = "laptopcomputer", onClick = { openLocalServers(sheets, store) })
        }
        if (store.servers.isNotEmpty()) {
            RowDivider()
            SettingsRow(tr("Export to Other Devices…"), icon = "square.and.arrow.up", onClick = { openExport(sheets, store) })
            RowDivider()
            SettingsRow(tr("Send Servers to TV…"), icon = "tv", onClick = { openServersToTv(sheets, store) })
        }
    }
}

/** Asks before a server is forgotten: only this device forgets it, with its key. */
internal fun askRemove(sheets: Sheets, store: Store, name: String) {
    // (the server this phone is kept on: Android goes on wanting a VPN that isn't there, as with Stop Using)
    val kept = store.thisDevice?.takeIf { it.keptOn && it.chosen?.server == name }
        ?.let { "\n\n" + tr("Always-on VPN is on for VPN Sync. Turn it off in Android's VPN settings too, or this phone may be left without internet.") }.orEmpty() +
        store.thisDevice?.blockStays(store, name)?.let { "\n\n" + it }.orEmpty()
    sheets.confirm(
        tr("Remove %@?", name),
        tr("Only this device forgets it, with its key. The server and its devices aren't touched.") + kept,
        confirm = tr("Remove from This Device"),
    ) { store.remove(name) }
}

/** A label over a row of [Choices], inset as the rows are, so both start where a row's icon does. */
@Composable
internal fun ChoiceRow(label: String, choices: @Composable () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp)) {
        Text(label, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.padding(bottom = 8.dp))
        choices()
    }
}

/** A row of exclusive choices (segmented buttons). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun <T> Choices(options: List<T>, selected: T, label: (T) -> String, onPick: (T) -> Unit) {
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        options.forEachIndexed { i, o ->
            SegmentedButton(
                selected = o == selected, onClick = { onPick(o) },
                shape = SegmentedButtonDefaults.itemShape(i, options.size),
                colors = segmentColors(),
                label = { Text(label(o), maxLines = 1) },
                icon = {},          // (the colour shows the chosen one; a tick pushed its label off centre)
            )
        }
    }
}

// MARK: the passphrase of an opened file

/** What the import sheet is doing: the passphrase, whether it's working, and what went wrong. */
internal class ImportModel(val store: Store) {
    var passphrase by mutableStateOf("")
    var working by mutableStateOf(false)
    var error by mutableStateOf<String?>(null)

    val canImport: Boolean get() = passphrase.isNotBlank() && !working

    /** Opens the file with the passphrase and takes its servers; [done] when that worked. */
    fun open(done: () -> Unit) {
        if (!canImport) return
        working = true; error = null
        val phrase = passphrase.trim()
        store.scope.launch {
            try {
                store.openImport(phrase)
                done()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = said(e)          // (a wrong passphrase, a file that isn't one, a key this app can't use)
            } finally {
                working = false
            }
        }
    }
}

/** The passphrase sheet for store.pendingImport. */
fun openImport(sheets: Sheets, store: Store) {
    val model = ImportModel(store)
    val file = store.pendingImport
    var me: Sheet? = null
    me = sheets.show(
        tr("Import Servers"), dismissLabel = tr("Cancel"),
        action = SheetAction(tr("Import"), enabled = { model.canImport }) { model.open { sheets.close(me) } },
        // closing the sheet gives the file up
        onClose = { if (store.pendingImport === file) store.pendingImport = null },
    ) { ImportContent(model, onDone = { sheets.close(me) }) }
}

@Composable
internal fun ImportContent(model: ImportModel, onDone: () -> Unit) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
    Column {
        Section(tr("Passphrase"), footer = null) {
            OutlinedTextField(
                value = model.passphrase, onValueChange = { model.passphrase = it.uppercase() },
                modifier = Modifier.fillMaxWidth().padding(12.dp).focusRequester(focus),
                singleLine = true, enabled = !model.working, isError = model.error != null,
                placeholder = { Text("XXXX-XXXX-XXXX-XXXX", fontFamily = FontFamily.Monospace) },
                textStyle = MaterialTheme.typography.titleMedium.copy(fontFamily = FontFamily.Monospace),
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, imeAction = ImeAction.Done, autoCorrectEnabled = false),
                keyboardActions = KeyboardActions(onDone = { model.open(onDone) }),
            )
        }
        val error = model.error
        if (error != null) ErrorLine(error) else Footnote(tr("The Mac showed it when it exported the file."))
        if (model.working) {
            Row(Modifier.padding(top = 16.dp, start = 6.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                Text(tr("Unlocking…"), style = MaterialTheme.typography.bodyMedium)
            }
        }
    }
}

// MARK: first run

/** A page of the website, in the language the app shows. */
fun websiteUrl(path: String): String = "https://vpnsync.bionicloud.net/" + (if (Strings.chinese) "zh/" else "") + path

/** No servers yet: what the app is, and the ways to get servers in. */
@Composable
fun WelcomeScreen(store: Store) {
    run {
        val sheets = LocalSheets.current
        Backdrop {
            Column(
                Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing).verticalScroll(rememberScrollState()),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                local.vpnsync.ui.servers.SampleBar()
                Column(Modifier.widthIn(max = 560.dp).padding(24.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
                    LucideIcon("lock.shield", size = 56.dp, tint = MaterialTheme.colorScheme.primary)
                    Text("VPN Sync", style = MaterialTheme.typography.displaySmall, fontWeight = FontWeight.Bold)
                    Text(
                        tr("See who's on your VPN servers, how much data they use, pause them, set limits, and add or remove devices."),
                        style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Card {
                        Text(tr("Get your servers in"), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        Spacer(Modifier.height(12.dp))
                        Step(1, tr("Export your servers to a file: from VPN Sync on a Mac, or from this app on another computer."))
                        Spacer(Modifier.height(10.dp))
                        // (a phone has no window to drop on: a file opens from Files, or is shared to the app)
                        val phone = Platforms.isSet && Platforms.current.os == "android"
                        Step(2, if (phone) tr("Open the file here with Import Servers…, or open it in Files or share it to VPN Sync.")
                            else tr("Open the file here, with Import Servers… or by dropping it on the window."))
                        Spacer(Modifier.height(10.dp))
                        Step(3, tr("Type the passphrase that was shown when the file was exported."))
                    }
                    Button({ pickServersFile(store) }, Modifier.fillMaxWidth().heightIn(min = 48.dp), colors = mainButtonColors()) {
                        LucideIcon("square.and.arrow.down", size = 18.dp, tint = Color.White)
                        Text(tr("Import Servers…"), Modifier.padding(start = 8.dp), fontWeight = FontWeight.SemiBold)
                    }
                    OutlinedButton({ openAddServer(sheets, store) }, Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
                        LucideIcon("plus", size = 18.dp)
                        Text(tr("Add Server…"), Modifier.padding(start = 8.dp), fontWeight = FontWeight.SemiBold)
                    }
                    if (store.hasLocalVpnSync()) {
                        OutlinedButton({ openLocalServers(sheets, store) }, Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
                            LucideIcon("laptopcomputer", size = 18.dp)
                            Text(tr("This Computer's vpn-sync…"), Modifier.padding(start = 8.dp), fontWeight = FontWeight.SemiBold)
                        }
                    }
                    if (!local.vpnsync.ui.AppStore.inSample) {
                        // made-up servers to look at, for anyone who has none yet (nothing of the real app is touched)
                        TextButton({ local.vpnsync.ui.AppStore.trySample() }, Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
                            Text(tr("Try It With Sample Servers"), fontWeight = FontWeight.SemiBold)
                        }
                        Text(
                            tr("Made-up servers, to look around. Your own aren't touched."),
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = androidx.compose.ui.text.style.TextAlign.Center, modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun Step(n: Int, text: String) {
    Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(
            "$n", fontSize = 13.sp, fontWeight = FontWeight.Bold, color = MaterialTheme.colorScheme.primary, textAlign = TextAlign.Center,
            modifier = Modifier.size(22.dp).clip(CircleShape).background(MaterialTheme.colorScheme.primary.copy(alpha = 0.2f)).padding(top = 2.dp),
        )
        Text(text, style = MaterialTheme.typography.bodyMedium)
    }
}

// MARK: the lock

/**
 * Over everything while store.locked. While the phone's unlock prompt is up, the lock is in the upper part of the
 * screen: the prompt is a panel of the system's over the lower part (the lower 62% on a OnePlus), and what's in the
 * middle would be behind it, leaving an empty strip above. Without the prompt (it was cancelled) it's in the middle.
 */
@Composable
fun LockScreen(store: Store) {
    BackPress { }                       // Back mustn't reach what's underneath
    // (a computer's question is a window of its own, not a panel over the lower part: the lock stays in the middle)
    val bias by animateFloatAsState(if (store.unlocking && !store.onComputer) LOCK_BIAS_BEHIND_PROMPT else 0f)
    // A keyboard's keys go to the button from the start, not to a field that was being typed in when the app locked.
    // (Touching the screen, Android gives a button no focus: the field's is taken away first, which also puts the
    // on-screen keyboard down.)
    val button = remember { FocusRequester() }
    val focus = LocalFocusManager.current
    LaunchedEffect(Unit) { focus.clearFocus(force = true); runCatching { button.requestFocus() } }
    Backdrop {
        Box(
            Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)
                // touches stop here, whatever is underneath: after the button has had them (the main pass, where a
                // child comes first; taken on the way down, the Unlock button never saw a tap). Only those that didn't
                // start on the button: a finger sends moves between down and up even when it stays put, and a tap
                // whose move was taken is cancelled, so on a phone Unlock did nothing.
                .pointerInput(Unit) {
                    awaitPointerEventScope {
                        val ours = mutableSetOf<PointerId>()        // pointers that went down off the button
                        while (true) {
                            for (c in awaitPointerEvent().changes) {
                                if (c.changedToDownIgnoreConsumed() && !c.isConsumed) ours += c.id
                                if (c.id in ours) c.consume()
                                if (!c.pressed) ours -= c.id
                            }
                        }
                    }
                },
            contentAlignment = BiasAlignment(0f, bias),
        ) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
                LucideIcon("lock", size = 44.dp)
                Text(tr("VPN Sync is locked"), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
                Button({ store.unlock() }, Modifier.focusRequester(button), colors = mainButtonColors()) { Text(tr("Unlock")) }
                store.lockProblem?.let { Text(it, style = MaterialTheme.typography.bodyMedium, textAlign = TextAlign.Center, modifier = Modifier.widthIn(max = 360.dp)) }
            }
        }
    }
}

/** Where the lock is while the unlock prompt is up: -1 is the top of the screen, 0 the middle. */
internal const val LOCK_BIAS_BEHIND_PROMPT = -0.75f
