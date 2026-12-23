package local.vpnsync.store

import local.vpnsync.model.AutoConnect
import local.vpnsync.model.SetupLink
import local.vpnsync.model.StoreError
import local.vpnsync.model.shellQuoted
import local.vpnsync.tr

/**
 * A one-time setup link whose profile connects by itself. The Wi-Fi names go over stdin, never in the command. The
 * answer is a secret: it's handed back and kept nowhere.
 */
suspend fun Store.autoConnectLink(server: String, device: String, mode: AutoConnect.Mode, wifi: List<String>): String {
    val (words, stdin) = AutoConnect.command(device, mode, wifi)
    val args = (listOf(shellQuoted(words[1])) + words.drop(2)).joinToString(" ")
    val out = newTool(server, "vpn-sub", words[0], args, timeout = 60, stdin = stdin)
    return SetupLink.address(out) ?: throw StoreError.Failed(tr("The server made no link."))
}
