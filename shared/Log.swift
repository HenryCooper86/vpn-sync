// Shared by the Mac and iPhone apps (os). A trail on the device for when something goes wrong: Apple's
// unified log, read on the same device (Console.app, `log show`). Nothing is sent anywhere.
// Never log key material, passphrases, tokens, setup links, subscription addresses or profile contents.
// Server and device names, IP addresses and host names are `privacy: .private` (shown as "<private>"
// unless the owner's own Mac reads its own log); counts, exit codes, error kinds and port numbers may be `.public`.
import Foundation
import os

enum Log {
    #if os(macOS)
    static let subsystem = "local.vpn-sync"
    #else
    static let subsystem = "local.vpnsync.phone"
    #endif
    /// vpn-sync runs (Mac)
    static let cli = Logger(subsystem: subsystem, category: "cli")
    /// the SSH connections (iPhone)
    static let ssh = Logger(subsystem: subsystem, category: "ssh")
    /// the live view of a server
    static let live = Logger(subsystem: subsystem, category: "live")
    static let lightsail = Logger(subsystem: subsystem, category: "lightsail")
    /// Hetzner, DigitalOcean and Vultr (iPhone)
    static let cloud = Logger(subsystem: subsystem, category: "cloud")
    static let backups = Logger(subsystem: subsystem, category: "backups")
    /// the file the Mac exports for the iPhone, and its import
    static let importing = Logger(subsystem: subsystem, category: "import")
    /// notifications, Shortcuts
    static let app = Logger(subsystem: subsystem, category: "app")

    /// What kind of error it was, in words that hold no names or addresses: the type and the case,
    /// or the code of a system error. (An error's own message may have a host or a path in it.)
    static func kind(_ e: Error) -> String {
        if let p = e as? POSIXError { return "posix \(p.code.rawValue)" }
        if let u = e as? URLError { return "url \(u.code.rawValue)" }
        return "\(type(of: e)).\(String(describing: e).prefix { $0 != "(" && $0 != " " && $0 != "\n" })"
    }
}
