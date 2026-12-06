// VPN Sync for iPhone: manage the same servers as the Mac app, over SSH from the phone.
import SwiftUI

@main
struct VPNSyncPhoneApp: App {
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .onOpenURL { url in store.startImport(url) }
                .onChange(of: phase) { _, p in
                    switch p {
                    case .active: store.becameActive()
                    case .background: store.wentToBackground(); Profiles.clear()
                    default: break
                    }
                }
                .task { debugImport(); store.serversChanged() }
                .task { await debugLater() }
        }
    }

    /// Test hook (DEBUG): -importFile <path in the app's container> -importPassphrase <p>.
    private func debugImport() {
        #if DEBUG
        let d = UserDefaults.standard
        guard let f = d.string(forKey: "importFile"), let p = d.string(forKey: "importPassphrase") else { return }
        let url = URL(fileURLWithPath: f.hasPrefix("/") ? f : NSHomeDirectory() + "/" + f)
        if let data = try? Data(contentsOf: url) {
            do { try store.importBundle(ServerBundle.open(data, passphrase: p)); try? FileManager.default.removeItem(at: url) }
            catch { store.show(error.localizedDescription) }
        }
        #endif
    }

    /// Test hook (DEBUG): -lockAfter <seconds> locks the app, -openAfter <seconds> opens the file
    /// -openFile <path in the app's container>, whatever is on screen then.
    private func debugLater() async {
        #if DEBUG
        let d = UserDefaults.standard
        if d.double(forKey: "lockAfter") > 0 {
            try? await Task.sleep(nanoseconds: UInt64(d.double(forKey: "lockAfter") * 1e9)); store.locked = true
        }
        if d.double(forKey: "openAfter") > 0, let f = d.string(forKey: "openFile") {
            try? await Task.sleep(nanoseconds: UInt64(d.double(forKey: "openAfter") * 1e9))
            store.pendingImport = readImport(URL(fileURLWithPath: f.hasPrefix("/") ? f : NSHomeDirectory() + "/" + f))
        }
        #endif
    }
}

struct RootView: View {
    @EnvironmentObject var store: Store
    @Environment(\.scenePhase) private var phase
    @State private var importing = false

    /// Locked, animating open right after unlock, or on the way to the app switcher.
    private var covered: Bool { store.locked || store.unlockedReveal || (phase != .active && store.lockEnabled && !store.servers.isEmpty) }

    var body: some View {
        ZStack {
            if store.servers.isEmpty { WelcomeView() } else { ServersView() }
            if store.locked { LockView() }          // until the lock's own window is up
        }
        .sheet(isPresented: $importing, onDismiss: { store.pendingImport = nil }) {
            if let d = store.pendingImport { ImportSheet(data: d) }
        }
        .toasts()
        .task(id: store.pendingImport != nil && !store.locked) { await showImport() }
        .onChange(of: [covered, store.locked], initial: true) { LockWindow.shared.show(covered, store) }
    }

    /// The import sheet can only be shown over the app's own view: Settings and the other sheets
    /// close themselves for it, and this waits until they have.
    private func showImport() async {
        guard store.pendingImport != nil, !store.locked, !importing else { return }
        for i in 0..<40 {
            guard let root = LockWindow.scene?.windows.first(where: { $0.windowLevel == .normal })?.rootViewController,
                  root.presentedViewController != nil else { break }
            if i == 10 { root.dismiss(animated: true) }       // a share sheet or file picker
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return }
        }
        importing = true
    }
}

/// The lock, in a window of its own: sheets and full-screen covers are above the app's views, so a
/// lock among those would leave an open device, its profiles and its QR code on screen.
@MainActor
final class LockWindow {
    static let shared = LockWindow()
    static var scene: UIWindowScene? { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first }
    private var window: UIWindow?
    private weak var before: UIWindow?
    private var hiding = false

    func show(_ on: Bool, _ store: Store) {
        guard on else {
            guard let w = window, !hiding else { return }
            hiding = true
            if w.isKeyWindow { before?.makeKey() }
            let duration = UIAccessibility.isReduceMotionEnabled ? 0.15 : 0.24
            UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                w.alpha = 0
            } completion: { _ in
                Task { @MainActor in
                    guard self.hiding, self.window === w else { return }
                    w.isHidden = true
                    self.window = nil
                    self.hiding = false
                }
            }
            return
        }
        hiding = false
        if let w = window {
            w.layer.removeAllAnimations()
            w.alpha = 1
            w.isHidden = false
        } else if let scene = Self.scene {
            let w = UIWindow(windowScene: scene)
            w.windowLevel = .alert + 1
            w.rootViewController = UIHostingController(rootView: LockView().environmentObject(store))
            w.accessibilityViewIsModal = true
            before = scene.keyWindow
            w.isHidden = false
            window = w
        }
        // locked, not just covered for a moment: typing mustn't reach what's underneath either
        if store.locked, let w = window, !w.isKeyWindow {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            w.makeKey()
        }
    }
}

/// Shows store.toast at the bottom. Sheets cover the root view, so each sheet that runs commands
/// adds this too, or its confirmations would be hidden behind it.
struct ToastOverlay: ViewModifier {
    @EnvironmentObject var store: Store
    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let t = store.toast {
                    Text(t).font(.subheadline).multilineTextAlignment(.center)
                        .card(18, padding: 14).padding(.horizontal, 20).padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .onTapGesture { store.toast = nil }
                }
            }
            .animation(.snappy, value: store.toast)
    }
}

extension View {
    func toasts() -> some View { modifier(ToastOverlay()) }
}

struct LockView: View {
    @EnvironmentObject var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Stays true after unlock until re-locked or the window is dismissed, so the icon never flips back to closed during fade-out.
    @State private var opened = false

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.16))
                    .frame(width: 96, height: 96)
                    .scaleEffect(opened ? 1 : 0.5)
                    .opacity(opened ? 1 : 0)
                Image(systemName: opened ? "lock.open.fill" : "lock.fill")
                    .font(.system(size: 44, weight: .medium))
                    .foregroundStyle(opened ? Color.green : Color.primary)
                    .contentTransition(.symbolEffect(.replace))
                    .scaleEffect(opened && !reduceMotion ? 1.12 : 1)
            }
            .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.36, dampingFraction: 0.65), value: opened)
            if store.locked || opened {
                VStack(spacing: 16) {
                    Text("VPN Sync is locked").font(.title3.weight(.semibold))
                    Button("Unlock") { store.unlock() }.buttonStyle(.borderedProminent)
                }
                .opacity(store.locked ? 1 : 0)
                .allowsHitTesting(store.locked)
                .animation(.easeOut(duration: 0.18), value: store.locked)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Backdrop())
        .onChange(of: store.unlockedReveal, initial: true) { _, now in
            if now { opened = true }
        }
        .onChange(of: store.locked) { _, now in
            if now { opened = false }
        }
    }
}
