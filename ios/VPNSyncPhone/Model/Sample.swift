// The sample servers: made-up servers anyone can look around in. Which one the app shows (the real servers
// or the sample) is one answer for the whole process, and where the app keeps its small settings follows it,
// so the sample never reads or writes what belongs to the real servers.
import Foundation

enum Sample {
    /// Launch argument -demo YES (screenshots, tests): the sample from the start, with no way out of it.
    static let launched = UserDefaults.standard.bool(forKey: "demo")
    /// Chosen in the app ("Try It With Sample Servers"). Not kept: a relaunch starts with the real servers.
    nonisolated(unsafe) static var chosen = false
    /// Whether the made-up servers are what the app shows now.
    static var on: Bool { launched || chosen }

    /// Where the sample keeps its settings: a store of its own, emptied at each start and at each leave.
    private static let suiteName = "local.vpnsync.sample"
    static var suite: UserDefaults { UserDefaults(suiteName: suiteName) ?? .standard }
    static func forget() { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
}

/// The small settings that belong to servers (ports, labels, the lock…): the real ones, or the sample's own.
enum Prefs {
    static var d: UserDefaults { Sample.chosen ? Sample.suite : .standard }
}
