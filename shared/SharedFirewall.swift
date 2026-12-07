// Shared by the Mac and iPhone apps (Foundation); the Mac uses it. A provider's firewall that guards other servers too,
// as vpn-sync names it, and the questions about such firewalls: vpn-sync changes one only with a yes for it
// (VPNSYNC_FW_OK, the ids of those the owner said yes to), and the Mac app asks about each one vpn-sync names.
import Foundation

/// A firewall at a provider that guards other servers too, as vpn-sync names it when it hasn't been told yes:
/// FIREWALL_SHARED=ID<TAB>NAME<TAB>OTHERS (the other servers with commas; "(not on this Mac)" after one that isn't).
struct SharedFirewall: Equatable, Hashable {
    var id: String
    var name: String
    var others: String

    static func parse(_ out: String) -> [SharedFirewall] {
        var seen: [SharedFirewall] = []
        for l in out.split(separator: "\n") where l.hasPrefix("FIREWALL_SHARED=") {
            let f = l.dropFirst("FIREWALL_SHARED=".count).split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3 else { continue }
            let s = SharedFirewall(id: f[0], name: f[1], others: f[2])
            if !seen.contains(s) { seen.append(s) }
        }
        return seen
    }
}

enum FirewallQuestions {
    /// A provider's firewall that guards other servers too is changed by vpn-sync only with a yes for it. Without one it
    /// names that firewall (FIREWALL_SHARED=) and, per command: a port change stops with exit 3 and nothing changed (ports
    /// set, ports fallback on, reality xhttp on, addon hop on, ssh-port on); ports open and sub on leave that firewall as
    /// it is and do the rest; an install, a restore and an add-on install go on and leave their ports closed there. After
    /// the question, what runs again with the yes (VPNSYNC_FW_OK): the same command, or for the installs vpn-sync ports
    /// open, which opens every VPN port of the server. Nil: nothing is asked (a stop or start says it in its notices; a
    /// port that would be closed stays open, which no single command can take back; an uninstall leaves them open).
    static func stepAgain(_ args: [String], code: Int32, server s: String) -> [String]? {
        if code == 3 || args.starts(with: ["ports", "open"]) || (args.first == "sub" && args[safe: 2] == "on") { return args }
        guard code == 0 else { return nil }
        // (a start after Stop and Close Ports for All: the ports it closed in such a firewall stay closed without a yes)
        if args.starts(with: ["server", "install"]) || args.first == "restore" || (args.first == "cloud" && args[safe: 1] == "start")
            || (args.first == "addon" && (args[safe: 2] == "install" || args[safe: 2] == "custom")) { return ["ports", "open", s] }
        return nil
    }

    /// After a run that named firewalls that guard other servers too: when running again can do what was left
    /// (stepAgain), `question` asks about each of them, one question each (with the ports a yes opens when it runs
    /// vpn-sync ports open), and `again` runs the command again with exactly the ids given a yes: a yes for one firewall
    /// is never a yes for another. A run again that names one not asked about yet (a port change names them one at a
    /// time) is asked about, and runs again with the grown list; one given a no, or a yes before (`fwOK`), isn't asked
    /// about twice. The end: the last run's code and output (after an install, its own code unless the run again
    /// failed, and both outputs), and the firewalls given a no.
    static func ask(_ args: [String], server s: String, fwOK: [String], first: (Int32, String),
                    question: (SharedFirewall, [String]?) async -> Bool,
                    again: ([String], [String]) async -> (Int32, String)) async -> (code: Int32, out: String, declined: [SharedFirewall]) {
        var result = first, cmd = args, last = first
        var ok = fwOK, asked = Set(fwOK), declined: [SharedFirewall] = []
        while let next = stepAgain(cmd, code: last.0, server: s) {
            let new = SharedFirewall.parse(last.1).filter { !asked.contains($0.id) }
            if new.isEmpty { break }
            let opening: [String]? = next.starts(with: ["ports", "open"]) ? portsLeftClosed(last.1) : nil
            var yes: [String] = []
            for f in new {
                guard asked.insert(f.id).inserted else { continue }
                if await question(f, opening) { yes.append(f.id) } else { declined.append(f) }
            }
            if yes.isEmpty { break }
            ok += yes
            let r = await again(next, ok)
            // (each run again does all of it again: the last one's code is the answer)
            result = next == args ? r : (r.0 == 0 ? first.0 : r.0, first.1 + r.1)
            cmd = next; last = r
        }
        return (result.0, result.1, declined)
    }

    /// The ports vpn-sync left closed in a shared firewall ("Hetzner firewall left as it is: allow UDP 51820 …"), as
    /// ["UDP 51820", "TCP 443"]; and those it left open there ("Hetzner firewall: TCP 8446 left open …").
    static func portsLeftClosed(_ out: String) -> [String] { portsSaid(out, #"left as it is: allow ([A-Z]+ [0-9]+(?:-[0-9]+)?)"#) }
    static func portsLeftOpen(_ out: String) -> [String] { portsSaid(out, #"firewall: ([A-Z]+ [0-9]+(?:-[0-9]+)?) left open"#) }
    private static func portsSaid(_ out: String, _ pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        var seen: [String] = []
        for m in re.matches(in: out, range: NSRange(out.startIndex..., in: out)) {
            if let r = Range(m.range(at: 1), in: out), !seen.contains(String(out[r])) { seen.append(String(out[r])) }
        }
        return seen
    }
}
