package local.vpnsync.ui.traffic

import androidx.compose.runtime.Composable
import local.vpnsync.store.ServerLive
import local.vpnsync.store.Store
import local.vpnsync.ui.Sheets

// STUBS: the traffic agent replaces this file (TrafficActivity.swift, ReportViews.swift).

@Composable
fun TrafficTab(store: Store, name: String, live: ServerLive) {}

@Composable
fun ActivityTab(store: Store, name: String, live: ServerLive) {}

/** How many events the Activity tab's title shows ("Activity (3)"). */
fun activityCount(live: ServerLive): Int = 0

/** The 24-hour (3-day, 7-day) report for the server, as a sheet. */
fun openServerReport(sheets: Sheets, store: Store, name: String, live: ServerLive) {}

/** A device's report, inside its device sheet. */
@Composable
fun DeviceReportSection(store: Store, name: String, live: ServerLive, device: String) {}
