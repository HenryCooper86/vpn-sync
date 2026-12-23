"""Connect Automatically: a device's WireGuard profile as an Apple configuration profile that says when the VPN
turns itself on (subinvite.py puts it on a setup page). The WireGuard app is asked for by its bundle identifier.

  away     on mobile data (a Mac: cable) and every Wi-Fi, but for the ones trusted
  always   on every network
  mobile   on mobile data only (iPhone and iPad; there's none for a Mac)

The rules are of the shapes the WireGuard app makes itself, so it shows them as its own settings and they can be
changed there. A profile's identifier comes from the device's name and its server's key: a later one for the same
device takes the earlier one's place, whatever the server is called or its address is by then."""
import hashlib, plistlib, re, uuid

MODES = ("away", "always", "mobile")
APPS = {"iphone": ("com.wireguard.ios", "Cellular"), "mac": ("com.wireguard.macos", "Ethernet")}
WIFI_MAX = 20


def wifi_ok(names):
    """Whether these can be names of Wi-Fi networks: 1 to 32 bytes each, as text."""
    return (len(names) <= WIFI_MAX and len(set(names)) == len(names)
            and all(0 < len(n.encode("utf-8", "replace")) <= 32 and not re.search("[\0-\x1f\x7f-\x9f\u2028\u2029\ufffd\ud800-\udfff]", n) for n in names))


def rules(mode, wifi, other):
    if mode == "always":
        return [{"Action": "Connect"}]
    if mode == "mobile":
        return [{"Action": "Connect", "InterfaceTypeMatch": other}, {"Action": "Disconnect", "InterfaceTypeMatch": "WiFi"}]
    return [{"Action": "Disconnect", "InterfaceTypeMatch": "WiFi", "SSIDMatch": list(wifi)},
            {"Action": "Connect", "InterfaceTypeMatch": "WiFi"}, {"Action": "Connect", "InterfaceTypeMatch": other}]


def value(conf, key):
    m = re.search(r"(?im)^\s*%s\s*=\s*(\S.*?)\s*$" % key, conf)
    return m.group(1) if m else ""


def profile(kind, name, server, conf, mode, wifi):
    """The profile's bytes for "iphone" (and iPad) or "mac", or None: this one can't do that."""
    if mode == "mobile" and kind == "mac": return None
    app, other = APPS[kind]
    ident = "local.vpnsync.auto." + hashlib.sha256(("%s\n%s" % (value(conf, "PublicKey"), name)).encode()).hexdigest()[:32]
    unique = lambda what: str(uuid.uuid5(uuid.NAMESPACE_OID, "\n".join([ident, kind, what, mode, *wifi, hashlib.sha256(conf.encode()).hexdigest()]))).upper()
    where = server or name
    vpn = {"PayloadType": "com.apple.vpn.managed", "PayloadVersion": 1, "PayloadIdentifier": ident + ".vpn", "PayloadUUID": unique("vpn"),
           "PayloadDisplayName": "VPN", "UserDefinedName": where, "VPNType": "VPN", "VPNSubType": app, "VendorConfig": {"WgQuickConfig": conf},
           "VPN": {"RemoteAddress": value(conf, "Endpoint") or where, "AuthenticationMethod": "Password",
                   "OnDemandEnabled": 1, "OnDemandRules": rules(mode, wifi, other)}}
    return plistlib.dumps({"PayloadType": "Configuration", "PayloadVersion": 1, "PayloadIdentifier": ident, "PayloadUUID": unique("profile"),
                           "PayloadDisplayName": "VPN: %s" % where, "PayloadDescription": "Turns the VPN on and off by itself. It needs the WireGuard app.",
                           "PayloadContent": [vpn]}, sort_keys=False)
