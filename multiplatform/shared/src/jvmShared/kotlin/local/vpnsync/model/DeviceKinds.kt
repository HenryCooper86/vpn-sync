package local.vpnsync.model

// What kind of device a VPN profile is used on: what the OpenVPN client reported (IV_PLAT /
// IV_GUI_VER, via vpn-status DEVINFO), else a guess from the name. WireGuard clients report nothing,
// so a WireGuard-only device is guessed from its name. Each app has its own icons, and the Mac lets
// the user choose the kind (the raw values are what it saves).

enum class DeviceKind {
    mac, iphone, ipad, androidPhone, androidTV, appleTV, windows, linux, phone, tablet, tv, laptop, unknown;

    val rawValue: String get() = name
    val id: String get() = name

    companion object {
        fun fromRaw(raw: String): DeviceKind? = entries.firstOrNull { it.name == raw }

        /** The OpenVPN report, else the name. */
        fun of(name: String, platform: String?): DeviceKind =
            platform?.let { from(it, name) } ?: guess(name)

        /** From the OpenVPN client's report, refined by the name (Android doesn't say phone, tablet or TV). */
        fun from(platform: String, name: String): DeviceKind? {
            val n = name.lowercase()
            return when (platform.lowercase()) {
                "ios" -> if (n.contains("ipad")) ipad else (if (isTV(n)) appleTV else iphone)
                "android" -> if (isTV(n)) androidTV else (if (isTablet(n)) tablet else androidPhone)
                "mac" -> mac
                "win", "windows" -> windows
                "linux" -> if (isTV(n)) tv else linux
                else -> null
            }
        }

        /** A guess from the device name alone. */
        fun guess(name: String): DeviceKind {
            val n = name.lowercase()
            fun has(vararg words: String) = words.any { n.contains(it) }
            if (has("ipad")) return ipad
            if (has("iphone")) return iphone
            if (has("appletv", "apple-tv", "apple_tv")) return appleTV
            if (has("androidtv", "android-tv", "android_tv", "firetv", "fire-tv", "shield")) return androidTV
            if (isTV(n)) return tv
            if (isTablet(n)) return tablet
            if (isMac(n)) return mac
            if (has("android", "pixel", "galaxy", "samsung", "xiaomi", "huawei", "oneplus")) return androidPhone
            if (has("windows", "win10", "win11", "desktop") || words(n).contains("pc")) return windows
            if (has("linux", "ubuntu")) return linux
            if (has("laptop", "book")) return laptop
            if (has("phone", "mobile")) return phone
            return unknown
        }

        /** "tab" only as a word ("galaxy-tab", "tab2"): it's in "stable" and "table" too. */
        private fun isTablet(n: String): Boolean = n.contains("tablet") || n.contains("galaxytab") || words(n).contains("tab")
        /**
         * "tv" at a word's start or end ("living-room-tv", "tv2", "samsungtv", "tvroom", "mitvbox"): not inside
         * a name ("matvey"), nor the names that start with it ("tvrtko", "tvrdy").
         */
        private fun isTV(n: String): Boolean = words(n).any { w ->
            w.endsWith("tv") || w.startsWith("tv") && !w.startsWith("tvrt") && !w.startsWith("tvrd")
                || listOf("tvbox", "tvstick", "mitv").any { w.contains(it) }
        }
        /**
         * "mac" at a word's end ("henrys-mac", "workmac"), or a Mac's own name ("macbookair", "imacpro", "macvm"):
         * not a name that only starts with it ("mackenzie").
         */
        private fun isMac(n: String): Boolean = words(n).any { w ->
            w.endsWith("mac") || w.startsWith("imac")
                || listOf("macbook", "macmini", "macpro", "macstudio", "macair", "macos").any { w.contains(it) } || w == "macvm"
        }
        private fun words(n: String): Set<String> {
            val out = mutableSetOf<String>()
            val cur = StringBuilder()
            for (c in n) {
                if (c.isLetter()) cur.append(c) else { if (cur.isNotEmpty()) out.add(cur.toString()); cur.clear() }
            }
            if (cur.isNotEmpty()) out.add(cur.toString())
            return out
        }
    }
}

/** "net.openvpn.connect.ios_3.7.4-7008" / "OCmacOS_3.8.1-5790" → "OpenVPN Connect 3.7.4"; null when not reported */
fun prettyClientApp(raw: String): String? {
    if (raw == "-" || raw.isEmpty()) return null
    val under = raw.indexOf('_')
    val version = if (under >= 0) raw.substring(under + 1).split("-").firstOrNull { it.isNotEmpty() } ?: "" else ""
    val lower = raw.lowercase()
    if (lower.contains("openvpn.connect") || lower.startsWith("ocmacos") || lower.startsWith("ocwindows")) {
        return if (version.isEmpty()) "OpenVPN Connect" else "OpenVPN Connect $version"
    }
    return raw
}
