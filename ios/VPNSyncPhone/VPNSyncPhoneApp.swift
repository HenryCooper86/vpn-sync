// VPN Sync for iPhone: manage the same servers as the Mac app, over SSH from the phone.
import SwiftUI

/// Holds the app's store. Going into the sample, or back, makes a new one: the two never share a store,
/// so nothing of one is in the other.
@MainActor
final class Session: ObservableObject {
    @Published private(set) var store = Store()

    func trySample() { switchTo(sample: true) }
    func leaveSample() { switchTo(sample: false) }

    private func switchTo(sample: Bool) {
        guard sample != Sample.chosen else { return }
        store.end()
        Sample.forget()                  // the sample starts from nothing, and leaves nothing
        DemoAnswers.reset()
        Sample.chosen = sample
        store = Store()
        Profiles.clear()
        store.becameActive(); store.serversChanged()      // what the app's root does once at launch
    }
}

@main
struct VPNSyncPhoneApp: App {
    @StateObject private var session = Session()
    @Environment(\.scenePhase) private var phase
    private var store: Store { session.store }

    init() {
        // no scroll bars anywhere, also in the lists, forms and sheets SwiftUI's own setting doesn't reach
        UIScrollView.appearance().showsVerticalScrollIndicator = false
        UIScrollView.appearance().showsHorizontalScrollIndicator = false
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .id(ObjectIdentifier(session.store))
                .environmentObject(session)
                .environmentObject(session.store)
                .onOpenURL { url in if url.scheme?.lowercased() == "vpnsync" { store.startTV(url) } else { store.startImport(url) } }
                .onChange(of: phase) { _, p in
                    switch p {
                    case .active: store.becameActive()
                    case .background: store.wentToBackground(); Profiles.clear()
                    default: break
                    }
                }
                .task { debugImport(); store.serversChanged() }
                #if VPNSYNC_TUNNEL
                .task { ThisDevice.begin(session) }
                #endif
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
        // -sampleAfter <seconds> taps "Try It With Sample Servers", -leaveAfter <seconds> then "Leave the Sample"
        if d.double(forKey: "sampleAfter") > 0 {
            try? await Task.sleep(nanoseconds: UInt64(d.double(forKey: "sampleAfter") * 1e9)); session.trySample()
        }
        if d.double(forKey: "leaveAfter") > 0 {
            try? await Task.sleep(nanoseconds: UInt64(d.double(forKey: "leaveAfter") * 1e9)); session.leaveSample()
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
    @State private var sendingToTV: TvSend?
    @EnvironmentObject var session: Session

    /// Locked, or in the background (what the app switcher's picture shows). Not when merely inactive: from
    /// iOS 27.2 a menu opening makes the app inactive, and the cover coming up closed every menu at once.
    private var covered: Bool { store.locked || (phase == .background && store.lockEnabled && !store.servers.isEmpty) }

    var body: some View {
        ZStack {
            if store.servers.isEmpty { WelcomeView() } else { ServersView() }
            if store.locked { LockView() }          // until the lock's own window is up
        }
        .sheet(isPresented: $importing, onDismiss: { store.pendingImport = nil }) {
            if let d = store.pendingImport { ImportSheet(data: d) }
        }
        .sheet(item: $sendingToTV) { SendToTVSheet(server: $0.server, to: $0.to) }
        .toasts()
        // everything still scrolls; the bars aren't drawn (sheets get this from here too)
        .scrollIndicators(.never)
        .task(id: store.pendingImport != nil && !store.locked) { await showImport() }
        .task(id: store.pendingTV != nil && !store.locked) { await showTV() }
        .onChange(of: [covered, store.locked], initial: true) { LockWindow.shared.show(covered, store) }
    }

    /// The import sheet can only be shown over the app's own view: Settings and the other sheets
    /// close themselves for it, and this waits until they have.
    private func showImport() async {
        guard store.pendingImport != nil, !store.locked, !importing else { return }
        if await clear() { importing = true }
    }

    private struct TvSend: Identifiable { let server: String, to: TvAddress; let id = UUID() }

    private func showTV() async {
        guard let to = store.pendingTV, !store.locked, let first = store.servers.first?.name, await clear() else { return }
        store.pendingTV = nil
        let chosen = store.prefs.string(forKey: "chosenServer").flatMap { store.live[$0] != nil ? $0 : nil }
        sendingToTV = TvSend(server: chosen ?? first, to: to)
    }

    /// Waits until nothing is shown over the app's own view; false when it's no longer wanted.
    private func clear() async -> Bool {
        for i in 0..<40 {
            guard let root = LockWindow.scene?.windows.first(where: { $0.windowLevel == .normal })?.rootViewController,
                  root.presentedViewController != nil else { break }
            if i == 10 { root.dismiss(animated: true) }       // a share sheet or file picker
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return false }
        }
        return true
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

    func show(_ on: Bool, _ store: Store) {
        guard on else {
            if let w = window {
                if w.isKeyWindow { before?.makeKey() }
                w.isHidden = true
                window = nil
            }
            return
        }
        if window == nil, let scene = Self.scene {
            let w = UIWindow(windowScene: scene)
            w.windowLevel = .alert + 1
            w.rootViewController = UIHostingController(rootView: LockView().environmentObject(store))
            w.accessibilityViewIsModal = true
            before = scene.keyWindow
            w.isHidden = false
            w.layoutIfNeeded()          // drawn now, before the system takes the app switcher's picture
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
                    HStack(alignment: .top, spacing: 10) {
                        Text(t).font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button { store.toast = nil } label: {
                            Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                                .frame(width: 28, height: 28).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Close"))
                    }
                        .banner().padding(.horizontal, 20).padding(.bottom, 12)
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

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill")
                .font(.system(size: 44, weight: .medium))
                .foregroundStyle(.primary)
            if store.locked {
                Text("VPN Sync is locked").font(.title3.weight(.semibold))
                Button("Unlock") { store.unlock() }.buttonStyle(MainButtonStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Backdrop())
    }
}

/// Stays at the top of the server list in the sample, so nobody takes the made-up servers for their own.
struct SampleBar: View {
    @EnvironmentObject var session: Session

    var body: some View {
        if Sample.chosen { bar }
    }

    private var bar: some View {
        HStack {
            Label("Sample servers", systemImage: "eye").font(.subheadline.weight(.semibold))
            Spacer()
            Button("Leave the Sample") { session.leaveSample() }
                .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

extension View {
    /// The sample's bar above the list. On iOS 26 as a bar of its own (the large title stays clear of it).
    @ViewBuilder func sampleBar() -> some View {
        if #available(iOS 26, *) { safeAreaBar(edge: .top, spacing: 0) { SampleBar() } }
        else { safeAreaInset(edge: .top, spacing: 0) { SampleBar() } }
    }
}
