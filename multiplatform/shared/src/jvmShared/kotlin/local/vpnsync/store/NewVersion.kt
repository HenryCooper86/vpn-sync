package local.vpnsync.store

// Is a newer VPN Sync out (app/NewVersion.swift, ios stays without it): once a day while the app is open it asks
// GitHub's public list of releases for the newest one's number, and sends nothing else: no query, no token, a plain
// User-Agent. The switch is in Settings; the sample (the demo store) never asks. The last answer is kept in between.

import kotlin.coroutines.CoroutineContext
import kotlin.time.Duration.Companion.hours
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import local.vpnsync.cloud.CloudRequest
import local.vpnsync.cloud.CloudTransport
import local.vpnsync.model.VersionCheck

private const val askedKey = "newVersionAskedAt"
private const val seenKey = "newestVersionSeen"
private const val dismissedKey = "newVersionDismissed"
private const val dayMs = 24L * 3600 * 1000

/** The newest release's number ("1.12.0"), or null when it can't be had (no answer, a text that isn't one). */
internal suspend fun askLatest(transport: CloudTransport, io: CoroutineContext): String? {
    val answer = try {
        withContext(io) {
            transport.send(CloudRequest(
                "GET", VersionCheck.latestURL,
                linkedMapOf("Accept" to "application/vnd.github+json", "User-Agent" to "VPN Sync"), null, 10.0,
            ))
        }
    } catch (e: CancellationException) { throw e } catch (_: Exception) { return null }
    if (answer.status !in 200..299) return null
    // (only tag_name is read; the rest of the answer is never used)
    val tag = try { (Kept.json.parseToJsonElement(answer.body.decodeToString()) as? JsonObject)?.get("tag_name") } catch (_: Exception) { null }
    return VersionCheck.number((tag as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull)
}

/**
 * Asks when the switch is on and it's a day since the last time; in between the last answer stands. A failure says
 * nothing and keeps it. Never asks in the sample, in the background, or when this app doesn't know its own version.
 */
suspend fun Store.checkLatest() {
    if (!checkNewVersions || demo || ended || inBackground || appVersion().isEmpty()) return
    val now = clock().toEpochMilli()
    val at = prefs.string(askedKey)?.toLongOrNull()
    if (at != null && now - at in 0 until dayMs) return
    prefs.setString(askedKey, now.toString())
    val v = askLatest(transport, io)
    if (v != null && checkNewVersions) { prefs.setString(seenKey, v); newestSeen = v }
}

/** Looks every hour whether a day has passed since it asked. Started once, when the app first comes to the front. */
internal fun Store.keepVersionFresh() {
    if (versionLoop != null || demo || appVersion().isEmpty()) return
    versionLoop = scope.launch {
        while (true) {
            checkLatest()
            delay(1.hours)
        }
    }
}

/** What Settings' switch does: off, the notice goes at once; on, it asks if a day has passed. */
fun Store.setCheckNewVersions(on: Boolean) {
    checkNewVersions = on
    prefs.setBool("checkNewVersions", on)
    if (on) { keepVersionFresh(); scope.launch { checkLatest() } }
}

/** Hides the notice for the version it names; a later one shows again. */
fun Store.dismissNewVersion() {
    val v = newVersion ?: return
    prefs.setString(dismissedKey, v)
    dismissedVersion = v
}

internal fun Store.loadNewVersion() {
    newestSeen = prefs.string(seenKey)
    dismissedVersion = prefs.string(dismissedKey)
}
