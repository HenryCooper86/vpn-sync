// How "Am I protected?" finds out: two public services over IPv4 and two over IPv6 say which address they see (the first
// answer counts), and the system says who its DNS servers are and which interface leads to them. Nothing is sent but the
// request itself, without cookies or the app's name.
import Foundation
import CFNetwork

enum ProtectionCheck {
    // (by address where there is one, so that it also answers when DNS doesn't)
    static let four = ["https://1.1.1.1/cdn-cgi/trace", "https://checkip.amazonaws.com"]
    static let six = ["https://[2606:4700:4700::1111]/cdn-cgi/trace", "https://api6.ipify.org"]

    // (somewhere in China and somewhere else: a VPN that's told to leave some addresses out leaves out the first most often)
    static let elsewhere = ["223.5.5.5", "114.114.114.114", "8.8.8.8", "151.101.1.140"]

    static func look() async -> Protection.Seen {
        async let a = first(four, v6: false)
        async let b = first(six, v6: true)
        let (v4, v6) = await (a, b)
        let tunnel = side("1.1.1.1") == .inside
        return Protection.Seen(v4: v4, v6: v6, way: tunnel ? .tunnel : proxied ? .proxy : .open,
                               v6Outside: v6 != nil && side("2606:4700:4700::1111") != .inside,
                               resolvers: resolvers().map { .init(address: $0, side: side($0)) },
                               split: tunnel && elsewhere.contains { side($0) == .outside })
    }

    // MARK: which address is seen

    private static func first(_ urls: [String], v6: Bool) async -> String? {
        await withTaskGroup(of: String?.self) { g in
            for u in urls { g.addTask { await ask(u, v6: v6) } }
            for await a in g { if let a { g.cancelAll(); return a } }
            return nil
        }
    }

    private static func ask(_ url: String, v6: Bool) async -> String? {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8; c.timeoutIntervalForResource = 8; c.waitsForConnectivity = false
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0", "Accept-Language": "en"]
        let s = URLSession(configuration: c); defer { s.finishTasksAndInvalidate() }
        guard let u = URL(string: url), let (d, r) = try? await s.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200, d.count < 5000 else { return nil }
        return address(in: String(decoding: d, as: UTF8.self), v6: v6)
    }

    /// The address in a service's answer: the whole of it, or its "ip=" line.
    static func address(in text: String, v6: Bool) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let a = lines.first(where: { $0.hasPrefix("ip=") }).map({ String($0.dropFirst(3)) }) ?? (lines.count == 1 ? lines[0] : nil) else { return nil }
        var four = in_addr(), six = in6_addr()
        return v6 ? (inet_pton(AF_INET6, a, &six) == 1 ? a : nil) : (inet_pton(AF_INET, a, &four) == 1 ? a : nil)
    }

    // MARK: this device

    /// A proxy that programs are told to use.
    private static var proxied: Bool {
        guard let p = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else { return false }
        return ["HTTPSEnable", "HTTPEnable", "SOCKSEnable", "ProxyAutoConfigEnable"].contains { (p[$0] as? Int ?? 0) != 0 }
    }

    /// Which way packets to this address leave. (Connecting a UDP socket sends nothing; it only picks the way.)
    static func side(_ address: String) -> Protection.Resolver.Side {
        var hints = addrinfo(), res: UnsafeMutablePointer<addrinfo>?
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV; hints.ai_socktype = SOCK_DGRAM
        guard getaddrinfo(address, "53", &hints, &res) == 0, let ai = res else { return .outside }
        defer { freeaddrinfo(res) }
        let fd = socket(ai.pointee.ai_family, SOCK_DGRAM, 0)
        guard fd >= 0 else { return .outside }
        defer { close(fd) }
        var from = sockaddr_storage(), len = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let ok = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in
            connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) == 0 && getsockname(fd, p, &len) == 0
        } }
        guard ok, let mine = numeric(&from) else { return .outside }
        let name = interface(of: mine)
        return name.hasPrefix("lo") ? .own : ["utun", "ipsec", "ppp", "tun", "tap"].contains { name.hasPrefix($0) } ? .inside : .outside
    }

    private static func numeric(_ s: inout sockaddr_storage) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let len = socklen_t(s.ss_len)
        let rc = withUnsafePointer(to: &s) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getnameinfo($0, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) } }
        return rc == 0 ? String(cString: host) : nil
    }

    private static func interface(of address: String) -> String {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return "" }
        defer { freeifaddrs(list) }
        for i in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let i, let a = i.pointee.ifa_addr, [AF_INET, AF_INET6].contains(Int32(a.pointee.sa_family)) else { continue }
            var s = sockaddr_storage()
            memcpy(&s, a, Int(a.pointee.sa_len))
            if numeric(&s) == address { return String(cString: i.pointee.ifa_name) }
        }
        return ""
    }

    /// The DNS servers the system asks: libresolv's (resolv.h; Swift has no module for it), which has a VPN's when it sets some.
    static func resolvers() -> [String] {
        typealias Start = @convention(c) (UnsafeMutableRawPointer) -> Int32
        typealias Get = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, Int32) -> Int32
        typealias End = @convention(c) (UnsafeMutableRawPointer) -> Void
        guard let lib = dlopen("/usr/lib/libresolv.9.dylib", RTLD_NOW), let a = dlsym(lib, "res_9_ninit"), let b = dlsym(lib, "res_9_getservers"), let c = dlsym(lib, "res_9_ndestroy") else { return [] }
        let most = 8, each = 128          // (union res_sockaddr_union: 128 bytes; struct __res_state is about 550)
        let state = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 16), found = UnsafeMutableRawPointer.allocate(byteCount: most * each, alignment: 16)
        defer { state.deallocate(); found.deallocate() }
        memset(state, 0, 4096); memset(found, 0, most * each)
        guard unsafeBitCast(a, to: Start.self)(state) == 0 else { return [] }
        defer { unsafeBitCast(c, to: End.self)(state) }
        let n = Int(unsafeBitCast(b, to: Get.self)(state, found, Int32(most)))
        guard n > 0 else { return [] }
        return (0..<min(n, most)).compactMap { i in
            var s = sockaddr_storage()
            memcpy(&s, found + i * each, each)
            guard s.ss_len > 0 else { return nil }
            return numeric(&s)
        }
    }
}
