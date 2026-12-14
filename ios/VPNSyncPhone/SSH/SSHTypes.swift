// What an SSH command gives back, and the ways it fails. Foundation only, so the tests can compile it.
import Foundation

enum SSHError: LocalizedError {
    case hostKeyMismatch, badPinnedKey, authFailed, closed, timeout
    /// A command that went on until now ended with this exit code and these error lines.
    case command(Int, String)
    var errorDescription: String? {
        switch self {
        case .hostKeyMismatch: return String(localized: "The server's host key doesn't match the one VPN Sync trusts. Not connecting.")
        case .badPinnedKey: return String(localized: "The trusted host key for this server is missing or damaged; export the servers from the Mac again.")
        case .authFailed: return String(localized: "The server didn't accept the key.")
        case .closed: return String(localized: "The connection closed.")
        case .timeout: return String(localized: "The server didn't answer in time.")
        case .command(let code, let err):
            let msg = err.split(separator: "\n").suffix(2).joined(separator: " ")
            return msg.isEmpty ? String(localized: "The server said no (exit \(code)).") : msg
        }
    }
}

/// The command never reached the server (the connection was already gone), so it's safe to run again.
struct NotSent: LocalizedError {
    let error: Error
    var errorDescription: String? { error.localizedDescription }
}

/// A command was sent, and nobody knows how it ended: the connection closed or went silent while it ran. The server may
/// have finished it, or be at it still; an error the server or the login gave, or a command never sent, isn't that.
func answerLost(_ e: Error) -> Bool {
    switch e {
    case is NotSent, is StoreError, is CancellationError: false
    case SSHError.hostKeyMismatch, SSHError.badPinnedKey, SSHError.authFailed, SSHError.command: false
    default: true
    }
}

struct CommandResult {
    var code: Int
    var stdout: Data
    var stderr: String
    var text: String { String(decoding: stdout, as: UTF8.self) }
}
