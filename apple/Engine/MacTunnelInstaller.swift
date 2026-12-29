// Mac: the part that connects is a system extension. The system installs it from inside the app, once the person says yes in
// System Settings, and takes it away with the app. (Never tried: it needs a signed app.)
#if os(macOS)
import Foundation
import SystemExtensions

@MainActor
final class MacTunnelInstaller {
    /// Whether this very build of it is installed and allowed: each has a number of its own (app/build-tunnel.sh). With the same
    /// number the system would say yes to an activation at once, and keep the one it has.
    func installed(_ part: TunnelPart) async -> Bool {
        let found = try? await run(OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: part.id, queue: .main))
        return (found ?? []).contains { $0.isEnabled && !$0.isUninstalling && $0.bundleVersion == part.version }
    }

    /// Throws TunnelFailed: `approval` as soon as the system waits for the person. Asked again after their yes, it's done at once.
    func install(_ part: TunnelPart) async throws {
        _ = try await run(OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: part.id, queue: .main))
    }

    private var running: [Ask] = []

    private func run(_ request: OSSystemExtensionRequest) async throws -> [OSSystemExtensionProperties] {
        let ask = Ask()
        // (the request keeps its delegate only weakly)
        running.append(ask)
        defer { running.removeAll { $0 === ask } }
        request.delegate = ask
        return try await withCheckedThrowingContinuation { c in
            ask.waiting = c
            OSSystemExtensionManager.shared.submitRequest(request)
        }
    }

    nonisolated static func why(_ e: Error) -> TunnelFailed.Why {
        guard let code = (e as? OSSystemExtensionError)?.code else { return .other }
        switch code {
        case .unsupportedParentBundleLocation: return .notInApplications
        case .authorizationRequired: return .approval
        case .missingEntitlement, .extensionNotFound, .codeSignatureInvalid, .validationFailed: return .missing
        case .forbiddenBySystemPolicy, .requestCanceled: return .notAllowed
        default: return .other
        }
    }

    private final class Ask: NSObject, OSSystemExtensionRequestDelegate {
        var waiting: CheckedContinuation<[OSSystemExtensionProperties], Error>?
        private func end(_ r: Result<[OSSystemExtensionProperties], Error>) { waiting?.resume(with: r); waiting = nil }

        // (always: whatever is there, the app goes with the one it carries)
        func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                     withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction { .replace }
        func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) { end(.failure(TunnelFailed(why: .approval))) }
        func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
            end(result == .completed ? .success([]) : .failure(TunnelFailed(why: .restart)))
        }
        func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) { end(.failure(TunnelFailed(why: MacTunnelInstaller.why(error)))) }
        func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) { end(.success(properties)) }
    }
}
#endif
