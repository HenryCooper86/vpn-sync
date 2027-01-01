#!/usr/bin/env python3
"""Makes the profiles that emulator.sh tries, out of one that works: profiles.py PHONE.ovpn FOLDER

PHONE.ovpn is what server/install.sh writes, with a UDP and a TCP address. udp, tcp and both work; the others each have one
thing wrong, or one directive more that a profile may bring along. The names are what emulator.sh calls them. Nothing of
any profile is printed, and the keys are only good for this. Needs openssl.
"""
import os
import re
import subprocess
import sys

FILE = "/data/local/tmp/x"          # one that isn't there

ONE_MORE = {
    # what would run something
    "up": "script-security 2\nup /system/bin/id", "down": "down /system/bin/id", "route-up": "route-up /system/bin/id",
    "plugin": f"plugin {FILE}.so", "tls-verify": "tls-verify /system/bin/id", "ipchange": "ipchange /system/bin/id",
    "learn-address": "learn-address /system/bin/id", "engine": "engine dynamic", "providers": "providers legacy",
    # what would open a port, or read or write a file
    "management": "management 127.0.0.1 7505", "management-hold": "management-hold", "management-client": "management-client",
    "log": f"log {FILE}", "log-append": f"log-append {FILE}", "status": f"status {FILE}", "writepid": f"writepid {FILE}",
    "syslog": "syslog", "daemon": "daemon", "cd": "cd /data/local/tmp", "chroot": "chroot /", "tmp-dir": "tmp-dir /data/local/tmp",
    "config": f"config {FILE}", "askpass": f"askpass {FILE}", "capath": "capath /data/local/tmp", "replay-persist": f"replay-persist {FILE}",
    "crl-verify-file": f"crl-verify {FILE}", "extra-certs-file": f"extra-certs {FILE}", "secret": f"secret {FILE}",
    "pkcs12-file": f"pkcs12 {FILE}", "pkcs12-inline": "<pkcs12>\nAAAA\n</pkcs12>",
    # who it is
    "auth-user-pass": "auth-user-pass", "auth-user-pass-file": f"auth-user-pass {FILE}",
    "auth-user-pass-inline": "<auth-user-pass>\nsomebody\nsomething\n</auth-user-pass>",
    # another way there
    "http-proxy": "http-proxy 10.0.2.2 19998", "http-proxy-file": f"http-proxy 10.0.2.2 19998 {FILE} basic",
    "socks-proxy": "socks-proxy 10.0.2.2 19998", "remote-random-hostname": "remote-random-hostname",
    "connection": "<connection>\nremote 10.0.2.2 19997 udp\n</connection>",
    "connection-up": "<connection>\nremote 10.0.2.2 19997 udp\nmanagement 127.0.0.1 7505\nup /system/bin/id\n</connection>",
    # directives inside others
    "setenv": "setenv SOMETHING 1", "setenv-safe": "setenv-safe SOMETHING 1", "setenv-generic": "setenv GENERIC_CONFIG 1",
    "setenv-client-cert": "setenv CLIENT_CERT 0", "setenv-opt-management": "setenv opt management 127.0.0.1 7505",
    "setenv-opt-http-proxy": "setenv opt http-proxy 10.0.2.2 19998",
    "comment-autologin": "# OVPN_ACCESS_SERVER_AUTOLOGIN=1\nauth-user-pass", "comment-pki": "# OVPN_ACCESS_SERVER_EXTERNAL_PKI=1",
    "ignore-management": "ignore-unknown-option management\nmanagement 127.0.0.1 7505",
    "ignore-http-proxy": "ignore-unknown-option http-proxy\nhttp-proxy 10.0.2.2 19998", "unknown": "some-unknown-thing 1",
    # routes and names
    "route-nopull": "route-nopull", "nopull-route": "route-nopull\nroute 192.168.77.0 255.255.255.0",
    "filter-gateway": "pull-filter ignore redirect-gateway", "gateway-local": "redirect-gateway local",
    "gateway-ipv6": "redirect-gateway ipv6", "gateway-not-ipv4": "redirect-gateway !ipv4", "redirect-private": "redirect-private",
    "route": "route 192.168.77.0 255.255.255.0", "route-around": "route 192.168.77.0 255.255.255.0 net_gateway",
    "route-ipv6": "route-ipv6 2000::/3", "route-name": "route www.example.com",
    "dns": "dhcp-option DNS 9.9.9.9", "dns-bad": "dhcp-option DNS nonsense", "dns-6": "dhcp-option DNS6 2620:fe::fe",
    "dns-domain": "dhcp-option DOMAIN example.com", "dns-server": "dns server 1 address 9.9.9.9",
    "dns-tls": "dns server 1 address 9.9.9.9\ndns server 1 transport DoT", "dhcp-proxy": "dhcp-option PROXY_HTTP 10.0.2.2 19998",
    "block-outside-dns": "block-outside-dns", "block-ipv6": "block-ipv6", "block-ipv4": "block-ipv4",
    # the rest
    "tun-mtu": "tun-mtu 1300", "ifconfig": "ifconfig 10.8.0.9 255.255.255.0", "keepalive": "keepalive 1 3",
    "inactive": "inactive 3", "compress": "compress lz4-v2", "comp-lzo": "comp-lzo", "cipher-old": "cipher BF-CBC",
    "tls-cipher": "tls-cipher DEFAULT:@SECLEVEL=0", "tls-version-min": "tls-version-min 1.0", "push-peer-info": "push-peer-info",
    "user": "user nobody", "mlock": "mlock", "mark": "mark 5", "local": "local 127.0.0.1", "lport": "lport 5",
    "fragment": "fragment 1200", "mode-server": "mode server", "tls-server": "tls-server", "relay-mode": "relay-mode",
}


def main(source, folder):
    with open(source, encoding="utf-8") as f:
        whole = f.read()
    os.umask(0o077)
    os.makedirs(folder, exist_ok=True)
    os.chdir(folder)

    def write(name, text):
        with open(name + ".ovpn", "w", encoding="utf-8") as f:
            f.write(text)

    def put(text, tag, new):
        return re.sub(rf"(<{tag}>\n).*?(</{tag}>)", lambda m: m[1] + new.strip() + "\n" + m[2], text, flags=re.S)

    def made(*command):
        subprocess.run(("openssl",) + command, check=True, stderr=subprocess.DEVNULL)

    def take(name):
        with open(name, encoding="utf-8") as f:
            text = f.read()
        return text

    udp = re.sub(r"^remote \S+ \d+ tcp$\n", "", whole, flags=re.M)
    tcp = re.sub(r"^remote \S+ \d+$\n", "", whole, flags=re.M)
    write("both", whole)

    made("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.crt", "-days", "30", "-subj", "/CN=Easy-RSA CA")
    made("req", "-newkey", "rsa:2048", "-nodes", "-keyout", "c.key", "-out", "c.csr", "-subj", "/CN=check")
    made("x509", "-req", "-in", "c.csr", "-CA", "ca.crt", "-CAkey", "ca.key", "-CAcreateserial", "-out", "c.crt", "-days", "30")
    key = "\n".join(["-----BEGIN OpenVPN Static key V1-----"] + [os.urandom(16).hex() for _ in range(16)] + ["-----END OpenVPN Static key V1-----"])
    for kind, text in (("udp", udp), ("tcp", tcp)):
        write(kind, text)
        write("tlscrypt-" + kind, put(text, "tls-crypt", key))
        write("cert-" + kind, put(put(text, "cert", take("c.crt")), "key", take("c.key")))
        write("ca-" + kind, put(text, "ca", take("ca.crt")))
        write("dead-" + kind, re.sub(r"^(remote \S+) \d+", r"\1 19999", text, flags=re.M))
    for f in ("ca.key", "ca.crt", "ca.srl", "c.key", "c.csr", "c.crt"):
        if os.path.exists(f):
            os.remove(f)
    write("garbage", "this is no profile\n" * 5)
    write("no-cert", re.sub(r"<cert>.*?</key>\n", "", udp, flags=re.S))
    write("bad-cert", put(udp, "cert", "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----"))
    write("name", re.sub(r"^remote \S+", "remote no-such-name.invalid", udp, flags=re.M))
    for name, lines in ONE_MORE.items():
        write("x-" + name, lines + "\n" + udp)
    alone = re.sub(r"^(remote|proto) .*\n", "", whole, flags=re.M)          # (else the address outside a block is the one taken)
    there = re.search(r"^remote (\S+ \d+)$", udp, re.M)[1]
    write("x-connection-alone", f"<connection>\nremote {there} udp\n</connection>\n" + alone)
    write("x-connection-alone-more", f"<connection>\nremote {there} udp\nmanagement 127.0.0.1 7505\nup /system/bin/id\nhttp-proxy 10.0.2.2 19998\n</connection>\n" + alone)
    write("x-dev-tap", re.sub(r"^dev tun$", "dev tap", udp, flags=re.M))
    write("x-not-client", re.sub(r"^client$\n", "", udp, flags=re.M))
    write("x-http-proxy-tcp", "http-proxy 10.0.2.2 19998\n" + tcp)
    write("x-setenv-opt-http-proxy-tcp", "setenv opt http-proxy 10.0.2.2 19998\n" + tcp)
    write("x-connection-http-proxy-tcp", f"<connection>\nremote {re.search(r'^remote (.*)$', tcp, re.M)[1]}\nhttp-proxy 10.0.2.2 19998\n</connection>\n" + alone)
    for tag in ("ca", "cert", "key", "tls-crypt"):          # a file where the text itself usually is
        write("file-" + tag, re.sub(rf"<{tag}>.*?</{tag}>", f"{tag} {FILE}", udp, flags=re.S))


main(*sys.argv[1:])
