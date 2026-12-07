package local.vpnsync.ui.servers

import androidx.compose.runtime.Composable
import local.vpnsync.store.Store

/**
 * The servers screen (ServersView.swift's ServersStack, ServersSummary, ServerCard, ServicesStrip): the summary, a
 * card per server, the settings button and the multi-server links. `selected` outlines the chosen server in a
 * sidebar; null on a phone. STUB: the servers agent replaces this file.
 */
@Composable
fun ServersList(store: Store, selected: String?, onOpen: (String) -> Unit) {}
