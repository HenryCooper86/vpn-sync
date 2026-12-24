package local.vpnsync.store

import local.vpnsync.model.ServerSites
import local.vpnsync.model.StoreError
import local.vpnsync.model.shellQuoted
import local.vpnsync.tr

/**
 * Which sites use the VPN on a device (vpn-sub sites): read, or with [choice] changed and read back. Changing makes
 * every subscription's files again, so it gets longer.
 */
suspend fun Store.sites(server: String, device: String, choice: ServerSites? = null): ServerSites {
    val args = (listOf(device) + choice?.toolWords.orEmpty()).joinToString(" ") { shellQuoted(it) }
    val out = newTool(server, "vpn-sub", "sites", args, timeout = if (choice == null) 30 else 180)
    return ServerSites.parse(out) ?: throw StoreError.Failed(tr("The server's answer couldn't be read."))
}
