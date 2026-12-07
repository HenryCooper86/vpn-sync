package local.vpnsync.ui.devices

import androidx.compose.runtime.Composable
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.ui.Sheets

// STUBS: the devices agent replaces this file (DeviceViews.swift, DeviceRuleViews.swift, PeopleViews.swift,
// SetupLinkViews.swift).

/** The Devices tab: the list, selecting and removing several, pause/resume; a device opens its sheet. */
@Composable
fun DevicesTab(store: Store, name: String, live: ServerLive) {}

fun openAddDevice(sheets: Sheets, store: Store, name: String, live: ServerLive) {}
fun openGuestPass(sheets: Sheets, store: Store, name: String, live: ServerLive) {}
fun openPeople(sheets: Sheets, store: Store, name: String, live: ServerLive) {}

/** Links for one device on several servers (from the servers screen). */
fun openMultiServerLinks(sheets: Sheets, store: Store) {}
