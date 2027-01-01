// Which routes and name servers come out of what a server may say (tun.sh builds and runs this).
#include <cstdio>
#include "../jni/tun.hpp"

static int bad = 0;
static std::string line(const Tun &t)
{
    std::string s;
    for (const auto &r : t.routes) s += r + " ";
    s += "dns";
    for (const auto &d : t.dns) s += " " + d;
    return s + (t.everything() ? "" : " besides");
}
static void is(const char *what, Tun t, const std::string &should)
{
    t.close();
    const std::string has = line(t);
    if (has != should) bad++;
    printf("%s %s: %s\n", has == should ? "ok  " : "FAIL", what, has.c_str());
}
static Tun tun(bool v4, bool v6)
{
    Tun t;
    if (v4) t.addresses.push_back("10.8.0.2/24"), t.v4.address = true;
    if (v6) t.addresses.push_back("fd00::2/64"), t.v6.address = true;
    t.dns = {"1.1.1.1", "2606:4700::1111"};
    return t;
}
int main()
{
    Tun t = tun(true, false); t.route("0.0.0.0", 0, false);
    is("no IPv6 at the server: nothing of it, so Android blocks it", t, "0.0.0.0/0 dns 1.1.1.1");
    t.v6.blocked = true;
    is("the same, and block-ipv6", t, "0.0.0.0/0 dns 1.1.1.1");
    t.route("2001:db8::", 32, true);
    is("a route of IPv6 without an address: all of it", t, "0.0.0.0/0 2001:db8::/32 ::/0 dns 1.1.1.1");
    t = tun(true, false); t.route("0.0.0.0", 1, false); t.route("128.0.0.0", 1, false);
    is("everything in two halves", t, "0.0.0.0/1 128.0.0.0/1 dns 1.1.1.1");
    t = tun(true, false);
    for (int bits = 1; bits <= 24; bits++) // everything but 192.168.77.0/24
    {
        const unsigned home = 0xC0A84D00u, a = (home ^ (1u << (32 - bits))) & ~((1u << (32 - bits)) - 1);
        t.route(std::to_string(a >> 24) + "." + std::to_string(a >> 16 & 255) + "." + std::to_string(a >> 8 & 255) + "." + std::to_string(a & 255), bits, false);
    }
    const size_t n = t.routes.size(); t.close();
    if (n != 24 || t.routes.size() != n || !t.everything()) bad++, printf("FAIL ");
    else printf("ok   ");
    printf("everything but the home network: stays left out\n");
    t = tun(true, true); t.route("0.0.0.0", 0, false); t.route("::", 0, true);
    is("both kinds", t, "0.0.0.0/0 ::/0 dns 1.1.1.1 2606:4700::1111");
    t = tun(true, true); t.route("0.0.0.0", 0, false); t.route("2000::", 3, true);
    is("IPv6 as 2000::/3", t, "0.0.0.0/0 2000::/3 dns 1.1.1.1 2606:4700::1111");
    t = tun(true, true); t.route("0.0.0.0", 0, false); t.route("fd00::", 8, true);
    is("only the server's own IPv6: the rest mustn't go past", t, "0.0.0.0/0 fd00::/8 ::/0 dns 1.1.1.1 2606:4700::1111");
    t = tun(true, true); t.route("0.0.0.0", 0, false);
    is("an IPv6 address and no route", t, "0.0.0.0/0 ::/0 dns 1.1.1.1 2606:4700::1111");
    t = tun(false, true); t.route("::", 0, true);
    is("no IPv4 at the server", t, "::/0 dns 2606:4700::1111");
    t = tun(true, false); t.route("192.168.77.0", 24, false);
    is("a VPN for one network", t, "192.168.77.0/24 dns 1.1.1.1 besides");
    t.v6.blocked = true;
    is("the same, and block-ipv6", t, "192.168.77.0/24 ::/0 dns 1.1.1.1 besides");
    t.v6.blocked = false, t.v4.blocked = true;
    is("the same, and block-ipv4, which counts for nothing with an address", t, "192.168.77.0/24 dns 1.1.1.1 besides");
    is("nothing at all", tun(true, false), "dns 1.1.1.1 besides");
    t = tun(true, false); t.route("0.0.0.0", 0, false); t.route("0.0.0.0", 0, false);
    is("the same route twice", t, "0.0.0.0/0 dns 1.1.1.1");
    return bad ? 1 : 0;
}
