// What the tun is to be like: which addresses and name servers it has, and what is routed into it. Nothing in here is OpenVPN's
// or Android's, so check/tun.sh can try it on any computer.
#pragma once
#include <arpa/inet.h>
#include <algorithm>
#include <set>
#include <string>
#include <vector>

// What tun_builder_* said, one list for both kinds of address.
struct Tun
{
    std::vector<std::string> addresses, routes, dns, search;
    int mtu = 0;
    struct Family
    {
        const char *everything;
        bool address = false, all = false, blocked = false;
        double share = 0; // of its public addresses, as far as they're routed in here
    } v4{"0.0.0.0/0"}, v6{"::/0"};
    std::set<std::string> seen;

    void route(const std::string &address, int prefix, bool ipv6)
    {
        const std::string r = address + "/" + std::to_string(prefix);
        if (!seen.insert(r).second) return;
        routes.push_back(r);
        Family &f = ipv6 ? v6 : v4;
        if (prefix == 0) f.all = true;
        // (IPv6's public ones are 2000::/3, and that is what servers often push instead of everything)
        unsigned char b[16] = {};
        if (ipv6 && (inet_pton(AF_INET6, address.c_str(), b) != 1 || (b[0] ^ 0x20) >> (8 - std::min(prefix, 3)))) return;
        double part = 1;
        for (int bits = ipv6 ? 3 : 0; bits < prefix; bits++) part /= 2;
        f.share += part;
    }
    // (half: what is left out on purpose, such as the home network, is little, and a VPN for a few networks has little in it)
    static bool whole(const Family &f) { return f.share >= 0.5; }
    bool everything() const { return whole(v4) || whole(v6); }

    // When everything is to use the VPN, that goes for the kind of address too that the server has nothing for, or only a
    // part. Android refuses a kind of address by itself, and at once, as long as the tun has nothing at all of it: no
    // address, no route, no name server, and nobody allows it. Where that isn't so, all of it is routed in here, where it
    // leads nowhere. Else it would go past the VPN.
    void close()
    {
        const bool besides = !everything();
        for (Family *f : {&v4, &v6})
        {
            const bool six = f == &v6;
            const auto ours = [six](const std::string &a) { return (a.find(':') != std::string::npos) == six; };
            if (!f->address) dns.erase(std::remove_if(dns.begin(), dns.end(), ours), dns.end());
            const bool nothing = !f->address && std::none_of(routes.begin(), routes.end(), ours);
            if (!f->all && ((f->blocked && !f->address) || (!besides && !whole(*f))) && (besides || !nothing)) routes.push_back(f->everything), f->all = true;
        }
        if (mtu <= 0) mtu = 1500;
    }
};
