package local.vpnsync.link

import com.wireguard.config.BadConfigException
import com.wireguard.config.Config
import java.net.InetAddress

/** What Android is to be told of the tun, whichever core reads from it. */
internal data class TunSpec(
    val addresses: List<Net>, val routes: List<Net>, val dns: List<InetAddress>, val search: List<String>, val mtu: Int, val apps: LinkProfile.Apps,
    /** IPv4 and IPv6 both go on when only one of them is routed in here. Not when everything is to use the VPN: what it can't take is blocked then. */
    val besides: Boolean,
) {
    data class Net(val address: InetAddress, val prefix: Int)

    companion object {
        /**
         * As WireGuard's app has it: from GoBackend.java of WireGuard for Android, written anew in Kotlin and changed.
         * Copyright © 2017-2025 WireGuard LLC. All Rights Reserved. SPDX-License-Identifier: Apache-2.0
         */
        fun of(c: Config): TunSpec {
            val own = c.`interface`
            val routes = c.peers.flatMap { p -> p.allowedIps.map { Net(it.address, it.mask) } }
            return TunSpec(own.addresses.map { Net(it.address, it.mask) }, routes, own.dnsServers.toList(), own.dnsSearchDomains.toList(), own.mtu.orElse(1280),
                LinkProfile.Apps(own.includedApplications.toList(), own.excludedApplications.toList()),
                besides = c.peers.size != 1 || routes.none { it.prefix == 0 })
        }
    }
}

/** A profile as its core and Android take it: which core, its settings (the keys are in there), and the tun. */
internal class Ready(val kind: Int, val settings: String, val tun: TunSpec) {
    override fun toString(): String = "Ready($kind)"
}

/** [profile] made ready. Looks up the server's name, so it may take a while; throws [LinkFailed]. */
internal fun ready(profile: TypedProfile, options: LinkOptions, own: String, installed: (String) -> Boolean): Ready {
    // (WireGuard's parser refuses the disguise's lines)
    val disguise = when (profile.type) {
        LinkType.WireGuard -> null
        LinkType.AmneziaWG -> AmneziaConf.split(profile.text) ?: throw LinkFailed(LinkFailed.Why.Other)
        else -> throw LinkFailed(LinkFailed.Why.Other)
    }
    val c = try { Config.parse(LinkProfile.withApps(disguise?.plain ?: profile.text, options, own, installed).byteInputStream()) }
        // (without what the parser says: it quotes the line, which may be the key's)
        catch (_: BadConfigException) { throw LinkFailed(LinkFailed.Why.Other) }
    if (c.peers.any { p -> p.endpoint.isPresent && !p.endpoint.get().resolved.isPresent }) throw LinkFailed(LinkFailed.Why.NoName)
    val settings = c.toWgUserspaceString()
    return if (disguise == null) Ready(Native.WIREGUARD, settings, TunSpec.of(c)) else Ready(Native.AMNEZIAWG, disguised(settings, disguise.uapi), TunSpec.of(c))
}

/** The disguise's lines come right after the key: they have to be there before the first peer. */
private fun disguised(settings: String, disguise: List<String>): String =
    settings.lines().flatMap { l -> if (l.startsWith("private_key=")) listOf(l) + disguise else listOf(l) }.joinToString("\n")
