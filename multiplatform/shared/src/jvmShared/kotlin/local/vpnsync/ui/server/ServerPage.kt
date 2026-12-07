package local.vpnsync.ui.server

import androidx.compose.runtime.Composable
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store

/**
 * One server's page (ServerView.swift, UpkeepViews.swift): the header, ports and their dots, Check Profiles, the
 * allowance, the speed test, upkeep, services, then Devices · Traffic · Activity. `onBack` shows a back arrow on a
 * phone; null in the wide window's detail pane. STUB: the server-page agent replaces this file.
 */
@Composable
fun ServerPage(store: Store, name: String, live: ServerLive, onBack: (() -> Unit)?) {}
