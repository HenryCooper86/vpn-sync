package local.vpnsync.ui.settings

import androidx.compose.runtime.Composable
import local.vpnsync.store.Store
import local.vpnsync.ui.Sheets

// STUBS: the servers agent replaces this file (SettingsView.swift: settings, the import sheet, the welcome screen,
// the lock; plus adding a server by hand, this computer's vpn-sync servers, and export for a phone).

/** Settings, as a sheet. */
fun openSettings(sheets: Sheets, store: Store) {}

/** The passphrase sheet for store.pendingImport. */
fun openImport(sheets: Sheets, store: Store) {}

/** No servers yet: what the app is, and the ways to get servers in. */
@Composable
fun WelcomeScreen(store: Store) {}

/** Over everything while store.locked. */
@Composable
fun LockScreen(store: Store) {}
