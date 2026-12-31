package local.vpnsync.link

/**
 * A kind of VPN this device's own connection can be. [id] is what is kept and sent, so it never changes; [shown] is the
 * name people know it by, the same in every language. The order is the order a choice is listed in, and the first one a
 * device has is used when nothing else was chosen.
 */
enum class LinkType(val id: String, val shown: String) {
    WireGuard("wireguard", "WireGuard"),
    AmneziaWG("amneziawg", "AmneziaWG"),
    Reality("reality", "Reality"),
    Hysteria2("hysteria2", "Hysteria2"),
    Shadowsocks("shadowsocks", "Shadowsocks"),
    OpenVPN("openvpn", "OpenVPN"),
}

/** A profile with the type that says which core takes it. */
data class TypedProfile(val type: LinkType, val text: String) {
    /** The type alone: the text holds keys, and what is printed ends up in logs and test output. */
    override fun toString(): String = "TypedProfile(${type.id})"
}
