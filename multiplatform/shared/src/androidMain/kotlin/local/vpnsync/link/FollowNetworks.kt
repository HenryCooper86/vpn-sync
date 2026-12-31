package local.vpnsync.link

import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collectLatest

/** How long the networks have to stay as they are before they're told of. */
internal const val QUIET_MS = 1_000L
/** When to try again after new sockets couldn't be had. */
internal const val AGAIN_MS = 5_000L

/**
 * When the tunnel's library is told that the device is on another network: what [AndroidTunnel] does with the networks,
 * apart from Android. [networks]: those under the VPN, and whether each leads to the internet; the first is what the
 * tunnel was started on. [changed]: tells the library, and gives its code back. Changes that come together are one. Where
 * new sockets couldn't be had there are none at all, so that is tried again without waiting for the next change. It goes
 * on for as long as it isn't cancelled.
 */
internal suspend fun <N> followNetworks(networks: Flow<Map<N, Boolean>>, changed: suspend () -> Int) {
    var told: Map<N, Boolean>? = null
    // (the last try left no sockets: then also the network that was told of before is news, and a try that a change cuts off
    // isn't forgotten)
    var failed = false
    networks.collectLatest { now ->
        delay(QUIET_MS)
        // (the first is what it was started on)
        if (told == null) told = now
        if (now.isEmpty() || (now == told && !failed)) return@collectLatest
        while (true) {
            val code = changed()
            if (code == 0) told = now
            failed = code != 0 && code != Native.NONE && code != Native.ENDED
            if (!failed) break
            delay(AGAIN_MS)
        }
    }
}
