package local.vpnsync.link

import android.content.pm.PackageManager
import com.wireguard.config.BadConfigException
import com.wireguard.config.Config
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress
import java.net.UnknownHostException
import java.util.concurrent.ConcurrentHashMap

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

        /**
         * For the types whose profile is a link, which says nothing of a tun. The address is only this device's end of it. All
         * of IPv6 goes in too: without an address for it, and with the server maybe without any, it's blocked and doesn't
         * go past the VPN. The name servers are those that the server names to apps with a subscription (server/lib/subrender.py).
         */
        fun ofLink(apps: LinkProfile.Apps?): TunSpec = TunSpec(
            listOf(net("172.19.0.1", 30)), listOf(net("0.0.0.0", 0), net("::", 0)), NAMES.map(::address), emptyList(),
            // (what [XrayConfig] says too: the library takes the smaller of the two)
            mtu = 1500, apps ?: LinkProfile.Apps(emptyList(), emptyList()), besides = false,
        )

        /**
         * While OpenVPN's server hasn't said yet what the tun should be like: all of IPv4 goes in, and leads nowhere. There is
         * nothing of IPv6 in it, so Android refuses that at once by itself.
         */
        fun meanwhile(apps: LinkProfile.Apps?): TunSpec = TunSpec(
            listOf(net("172.19.0.1", 30)), listOf(net("0.0.0.0", 0)), listOf(address(NAMES[0])), emptyList(),
            mtu = 1500, apps ?: LinkProfile.Apps(emptyList(), emptyList()), besides = false,
        )

        /**
         * As OpenVPN's server has it (androidopenvpn/README.md, "The tun"), and nothing added for IPv6: where the server has
         * none, Android refuses it, for as long as there is nothing of it here. Only without any name server one is added, or
         * names would be asked for at the network's own. Throws an IllegalArgumentException for what isn't an address.
         */
        fun of(tun: OpenVpnNative.Tun, apps: LinkProfile.Apps): TunSpec {
            val addresses = tun.addresses.map(::net)
            val own = tun.dns.map(::address)
            val names = own.ifEmpty { (if (addresses.isNotEmpty() && addresses.all { it.address is Inet6Address }) NAMES_6 else NAMES).map(::address) }
            return TunSpec(addresses, tun.routes.map(::net), names, tun.search.toList(), tun.mtu, apps, tun.besides)
        }

        private val NAMES = listOf("1.1.1.1", "8.8.8.8")
        private val NAMES_6 = listOf("2606:4700:4700::1111", "2001:4860:4860::8888")

        /** (never a name: that would be looked up) */
        private fun address(s: String): InetAddress { require(ShareLink.isAddress(s)) { "not an address" }; return InetAddress.getByName(s) }
        /** "10.8.0.2/24" */
        private fun net(s: String) = Net(address(s.substringBefore('/')), s.substringAfter('/', "").toInt())
        private fun net(address: String, prefix: Int) = Net(InetAddress.getByName(address), prefix)
    }
}

/** Android's VpnService.Builder, as far as [makeTun] needs it. */
internal interface TunBuilder {
    /** This app goes past the VPN. Throws a NameNotFoundException when it isn't installed. */
    fun leaveOut(app: String)
    /** Only this one uses it, and the others that this is said of. Throws the same. */
    fun letIn(app: String)
    /** All of it but the apps. */
    fun tell(spec: TunSpec)
    /** Puts the tun in the place of the one there is; null when this app isn't let. */
    fun establish(): OwnTun?
}

/**
 * [Place.tun], with [b] as Android. Which apps it's for is looked at anew for each tun: an app can be uninstalled while the VPN
 * is up, and Android refuses the whole tun for one that isn't there, so that one is passed over. Android takes a tun that no app was
 * let into for one for all of them, so when none is left of a list of "only these" this throws. (VPN Sync itself is on every
 * such list that the person makes, [LinkProfile.chosenApps], so it takes a profile with a list of its own for that.)
 */
internal fun makeTun(spec: TunSpec, still: () -> Boolean, b: TunBuilder): OwnTun? {
    fun there(tell: () -> Unit): Boolean = try { tell(); true } catch (_: PackageManager.NameNotFoundException) { false }
    spec.apps.except.forEach { app -> there { b.leaveOut(app) } }
    if (spec.apps.only.isNotEmpty()) check(spec.apps.only.count { app -> there { b.letIn(app) } } > 0) { "none of the apps is there" }
    b.tell(spec)
    // (Android can keep one waiting for long. One that isn't wanted any more by then doesn't stay)
    if (!still()) return null
    val made = b.establish() ?: return null
    if (still()) return made
    made.close()
    return null
}

/**
 * A profile as its core and Android take it: which core, its settings (the keys are in there), and the tun; for OpenVPN the
 * one until its own is known ([TunSpec.meanwhile]). [patience]: [ProfileCheck.patience].
 */
internal class Ready(val kind: Int, val settings: String, val tun: TunSpec, val patience: Long = LinkModel.PATIENCE_MS) {
    override fun toString(): String = "Ready($kind)"

    companion object {
        /** Beside the kinds of [Native]: the one that is another library's ([OpenVpnNative]). */
        const val OPENVPN = 0
    }
}

/**
 * [profile] made ready. Looks up the server's name, so it may take a while; throws [LinkFailed]. [fromOutside]: the
 * profile came from someone else ([ProfileCheck.problemFromOutside]). [shut]: what is asked for in the usual way leads nowhere
 * just now, so WireGuard's names are asked for with [lookUp] too, and its library, which would ask by itself, gets the address.
 */
internal fun ready(
    profile: TypedProfile, options: LinkOptions, own: String, fromOutside: Boolean = false, shut: Boolean = false,
    lookUp: (String) -> Array<InetAddress> = InetAddress::getAllByName, installed: (String) -> Boolean,
): Ready {
    if (profile.type in LINKS) return readyLink(profile, options, own, fromOutside, lookUp, installed)
    if (profile.type == LinkType.OpenVPN) return readyOpenVpn(profile, options, own, fromOutside, lookUp, installed)
    // (WireGuard's parser refuses the disguise's lines)
    val disguise = when (profile.type) {
        LinkType.WireGuard -> null
        LinkType.AmneziaWG -> AmneziaConf.split(profile.text) ?: throw LinkFailed(LinkFailed.Why.Other)
        else -> throw LinkFailed(LinkFailed.Why.Other)
    }
    val plain = (disguise?.plain ?: profile.text).let { if (shut) withAddresses(it, lookUp) else it }
    val c = try { Config.parse(LinkProfile.withApps(plain, options, own, installed).byteInputStream()) }
        // (without what the parser says: it quotes the line, which may be the key's)
        catch (_: BadConfigException) { throw LinkFailed(LinkFailed.Why.Other) }
    if (c.peers.any { p -> p.endpoint.isPresent && !p.endpoint.get().resolved.isPresent }) throw LinkFailed(LinkFailed.Why.NoName)
    val settings = c.toWgUserspaceString()
    return if (disguise == null) Ready(Native.WIREGUARD, settings, TunSpec.of(c)) else Ready(Native.AMNEZIAWG, disguised(settings, disguise.uapi), TunSpec.of(c))
}

/**
 * Where names lead, for [ready]. What was found last is remembered while the app runs: with one that was connected and is over, the
 * network under the VPN may not find it, and the server is mostly where it was. [under] asks on that network.
 */
internal class Names(
    private val ask: (String) -> Array<InetAddress> = InetAddress::getAllByName, private val under: (String) -> Array<InetAddress>,
) {
    private val last = ConcurrentHashMap<String, Array<InetAddress>>()
    private fun found(host: String, there: Array<InetAddress>) = there.also { if (it.isNotEmpty()) last[host] = it }

    /** As every app asks. */
    fun usual(host: String): Array<InetAddress> = found(host, ask(host))

    /** While that would lead into a tun that nobody reads. */
    fun outside(host: String): Array<InetAddress> {
        // (asked as a name without a network, an address would lead nowhere)
        if (ShareLink.isAddress(host)) return arrayOf(InetAddress.getByName(host))
        return try { found(host, under(host)) } catch (e: UnknownHostException) { last[host] ?: throw e }
    }
}

/** [conf] with the address in place of each server's name. */
private fun withAddresses(conf: String, lookUp: (String) -> Array<InetAddress>): String = conf.lines().joinToString("\n") { line ->
    val at = line.substringBefore('#').substringAfter('=', "").trim()
    val host = at.substringBeforeLast(':').removeSurrounding("[", "]")
    if (!line.substringBefore('=').trim().equals("Endpoint", ignoreCase = true) || ShareLink.isAddress(host)) line
    else {
        val address = addressOf(host, fromOutside = false, lookUp) ?: throw LinkFailed(LinkFailed.Why.NoName)
        "Endpoint = ${if (':' in address) "[$address]" else address}:${at.substringAfterLast(':')}"
    }
}

private val LINKS = setOf(LinkType.Reality, LinkType.Hysteria2, LinkType.Shadowsocks)

private fun readyLink(
    profile: TypedProfile, options: LinkOptions, own: String, fromOutside: Boolean, lookUp: (String) -> Array<InetAddress>, installed: (String) -> Boolean,
): Ready {
    val problem = if (fromOutside) ProfileCheck.problemFromOutside(profile) else ProfileCheck.problem(profile)
    val link = ShareLink.parse(profile.text)
    if (problem != null || link == null) throw LinkFailed(LinkFailed.Why.Other)
    val address = addressOf(link.host, fromOutside, lookUp) ?: throw LinkFailed(LinkFailed.Why.NoName)
    return Ready(Native.XRAY, XrayConfig.config(profile, address), TunSpec.ofLink(LinkProfile.chosenApps(options, own, installed)))
}

private fun readyOpenVpn(
    profile: TypedProfile, options: LinkOptions, own: String, fromOutside: Boolean, lookUp: (String) -> Array<InetAddress>, installed: (String) -> Boolean,
): Ready {
    if ((if (fromOutside) ProfileCheck.problemFromOutside(profile) else ProfileCheck.problem(profile)) != null) throw LinkFailed(LinkFailed.Why.Other)
    val settings = OpenVpnConf.forLibrary(profile.text) { addressOf(it, fromOutside, lookUp) } ?: throw LinkFailed(LinkFailed.Why.NoName)
    return Ready(Ready.OPENVPN, settings, TunSpec.meanwhile(LinkProfile.chosenApps(options, own, installed)), ProfileCheck.patience(profile))
}

/**
 * Where [host] leads, for the library, which looks nothing up; null when it leads nowhere. IPv4 if there is one, as
 * WireGuard's library chooses: Android leaves out the kind that the device's network doesn't have. What no server can be at
 * is as good as nothing: a name that is blocked often leads to 0.0.0.0. [fromOutside]: neither to this device nor to its own
 * network, which a name can do as well as an address. It's looked at here and not when the profile comes, since a name can
 * lead elsewhere later, and what is looked at here is what is connected to. As no name found it's tried again: a Wi-Fi with
 * a page to sign in on leads every name to itself until then.
 */
internal fun addressOf(host: String, fromOutside: Boolean, lookUp: (String) -> Array<InetAddress>): String? {
    val there = try { lookUp(host).toList() } catch (_: UnknownHostException) { emptyList() }.filter {
        // (one on the link itself is nothing without its interface, which the library doesn't take)
        !it.isAnyLocalAddress && !it.isMulticastAddress && !(it is Inet6Address && it.isLinkLocalAddress) &&
            (!fromOutside || ShareLink.isPublic(it.hostAddress.orEmpty()))
    }
    return (there.firstOrNull { it is Inet4Address } ?: there.firstOrNull())?.hostAddress
}

/** The disguise's lines come right after the key: they have to be there before the first peer. */
private fun disguised(settings: String, disguise: List<String>): String =
    settings.lines().flatMap { l -> if (l.startsWith("private_key=")) listOf(l) + disguise else listOf(l) }.joinToString("\n")
