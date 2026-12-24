// Shared by the Mac and iPhone apps (Foundation only).
// Reach Home: what a server says about the home that's connected to it (vpn-home, and vpn-sync at-home on the Mac):
// "HOME <off|waiting|on|lost> <linux|mac|router|-> <its name|-> <network|-> <last heard of> <problem|->",
// "HOMEWHO <device|@person>" and "HOMEDEV <address there> <kind> <name> <what it calls itself|-> <address here> <on|off>".
import Foundation

struct ServerHome: Equatable {
    enum State: String { case off, waiting, on, lost }
    /// What at home calls the server.
    enum Way: String, CaseIterable, Identifiable {
        case linux, mac, router
        var id: String { rawValue }
        var title: String {
            switch self {
            case .linux: return String(localized: "Raspberry Pi or Linux")
            #if os(iOS)
            case .mac: return String(localized: "A Mac")
            #else
            case .mac: return String(localized: "This Mac")
            #endif
            case .router: return String(localized: "Your router")
            }
        }
        var about: String {
            switch self {
            case .linux: return String(localized: "Any small computer that stays on")
            case .mac: return String(localized: "If it stays at home, awake")
            case .router: return String(localized: "If it has WireGuard")
            }
        }
        var icon: String { self == .linux ? "cpu" : self == .mac ? "laptop" : "router" }
    }
    enum Kind: String {
        case files, printer, camera, media, smart, computer, web, router
        var title: String {
            switch self {
            case .files: return String(localized: "Files")
            case .printer: return String(localized: "Printer")
            case .camera: return String(localized: "Camera")
            case .media: return String(localized: "Films and music")
            case .smart: return String(localized: "Smart home")
            case .computer: return String(localized: "Computer")
            case .web: return String(localized: "Web page")
            case .router: return String(localized: "Router")
            }
        }
        var icon: String {
            switch self {
            case .files: return "hard-drive"
            case .printer: return "printer"
            case .camera: return "camera"
            case .media: return "film"
            case .smart: return "lightbulb"
            case .computer: return "monitor"
            case .web: return "globe"
            case .router: return "router"
            }
        }
    }
    struct Thing: Identifiable, Equatable {
        let address: String, kind: Kind, name: String
        /// What it calls itself on its own network.
        var called: String?
        /// Where the VPN's devices reach it.
        var here: String
        var on: Bool
        var id: String { address }
        var domain: String { name + ".home" }
        /// What it opens with: a web page, or a shared folder. nil: an app has to do it (a printer).
        var url: URL? {
            switch kind {
            case .files: return URL(string: "smb://\(domain)")
            case .computer, .printer: return nil
            default: return URL(string: "http://\(domain)")
            }
        }
    }

    var state = State.off
    var way: Way?
    var host: String?
    var network: String?
    var problem: String?
    /// Devices, and people with an @ before their name.
    var who: [String] = []
    var things: [Thing] = []

    var shared: Int { things.filter(\.on).count }
    var homeName: String { host ?? way?.title ?? String(localized: "Home") }

    /// The devices those are, of the ones there are: a person's all count.
    func devices(_ all: [String], person: (String) -> String?) -> [String] {
        all.filter { d in who.contains(d) || person(d).map { who.contains("@" + $0) } == true }
    }
    func whoText(_ count: Int) -> String {
        count == 0 ? (who.isEmpty ? String(localized: "Nobody yet. Choose who can.") : String(localized: "Nobody yet: who you chose has no device here."))
            : count == 1 ? String(localized: "1 device. Everyone else sees nothing of your home.")
            : String(localized: "\(count) devices. Everyone else sees nothing of your home.")
    }

    var headline: String {
        switch state {
        case .off: return String(localized: "No home yet")
        case .waiting: return String(localized: "Waiting for home to connect")
        case .on: return String(localized: "Home is connected")
        case .lost: return String(localized: "Home isn't connected")
        }
    }
    func problemText(_ server: String) -> String? {
        if state == .lost { return String(localized: "\(homeName) hasn't answered for a few minutes. Is it on, and online?") }
        guard let p = problem else { return nil }
        if p.hasPrefix("its rules aren't in the firewall") { return String(localized: "Its firewall rules are missing; the server puts them back within a minute.") }
        if p.hasPrefix("the .home names aren't answered") { return String(localized: "The .home names don't work right now. \(server) starts them again by itself.") }
        return p
    }

    /// The server's refusals, in the app's language; nil: something else
    static func refusal(_ out: String) -> String? {
        if out.contains("home isn't connected now") { return String(localized: "Home isn't connected right now, so nothing could be looked up there.") }
        if out.contains("home's network isn't known yet") { return String(localized: "The computer at home hasn't said what its network is yet. Try again in a minute.") }
        if out.contains("another one's name") { return String(localized: "Something else at home has that name.") }
        if out.contains("isn't in a home network now") { return String(localized: "This Mac isn't in a home network now. Connect it to your Wi-Fi or a cable at home.") }
        if out.contains("can't be the one at home by itself") { return String(localized: "This copy of VPN Sync can't do it. Put VPN Sync in the Applications folder, or install the newest version.") }
        if out.contains("not a home network") { return String(localized: "That isn't a home network. It looks like 192.168.1.0/24.") }
        if out.contains("no WireGuard of its own") { return String(localized: "This server's system can't do it: it has no WireGuard of its own.") }
        return nil
    }

    /// The command or settings in the answer to "setup" and "code": all but the lines above. They hold home's key.
    static func code(_ out: String) -> String {
        out.components(separatedBy: "\n").filter { l in !["HOME\t", "HOMEWHO\t", "HOMEDEV\t", "  ", "vpn-sync"].contains { l.hasPrefix($0) } }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// A name as the server takes it: "Family Files" is family-files; nil when nothing is left of it.
    static func name(_ typed: String) -> String? {
        var s = typed.lowercased().trimmingCharacters(in: .whitespaces)
        if s.hasSuffix(".home") { s.removeLast(5) }
        s = String(s.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }.prefix(32))
        while s.contains("--") { s = s.replacingOccurrences(of: "--", with: "-") }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return s.isEmpty ? nil : s
    }

    /// nil: no HOME line
    static func parse(_ out: String) -> ServerHome? {
        func field(_ s: String) -> String? { s == "-" || s.isEmpty ? nil : s }
        var h: ServerHome?
        for line in out.split(separator: "\n") {
            let f = line.components(separatedBy: "\t")
            if f[0] == "HOME", f.count >= 7, let s = State(rawValue: f[1]) {
                h = ServerHome(state: s, way: Way(rawValue: f[2]), host: field(f[3]), network: field(f[4]), problem: field(f[6]))
            } else if f[0] == "HOMEWHO", f.count >= 2 { h?.who.append(f[1]) }
            else if f[0] == "HOMEDEV", f.count >= 7 {
                h?.things.append(Thing(address: f[1], kind: Kind(rawValue: f[2]) ?? .web, name: f[3], called: field(f[4]), here: f[5], on: f[6] == "on"))
            }
        }
        return h
    }
}
