// The iPad's home: the servers in a sidebar, the chosen server's page beside it. In a narrow window
// (Slide Over, a narrow Split View) the split view shows one column at a time, like the iPhone's stack.
import SwiftUI

/// iPhone: one stack. iPad: the sidebar and the server.
struct ServersView: View {
    var body: some View {
        if UIDevice.current.userInterfaceIdiom != .pad { ServersStack() }
        else if forcedCompact { ServersSplit().environment(\.horizontalSizeClass, .compact) }
        else { ServersSplit() }
    }

    /// Test hook (DEBUG): -compact YES lays the iPad out as in a narrow window, for screenshots.
    private var forcedCompact: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "compact")
        #else
        false
        #endif
    }
}

struct ServersSplit: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var router = Router.shared
    /// The server shown, kept for the next launch.
    /// (kept in the store's own settings: the sample's names never reach the real ones)
    @State private var chosen = ""
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var column: NavigationSplitViewColumn = .sidebar
    @State private var settings = false
    @State private var protection = false

    private var current: String? { store.server(chosen) != nil ? chosen : nil }

    var body: some View {
        NavigationSplitView(preferredCompactColumn: $column) {
            sidebar
        } detail: {
            NavigationStack {
                if let name = current, let live = store.live[name] {
                    ServerView(name: name, live: live).id(name)
                } else {
                    ContentUnavailableView("No server chosen", systemImage: "server.rack", description: Text("Choose a server in the sidebar."))
                        .background(Backdrop())
                }
            }
        }
        .sheet(isPresented: $settings) { SettingsView() }
        .sheet(isPresented: $protection) { ProtectionSheet() }
        .onChange(of: store.pendingImport) { _, d in if d != nil { settings = false; protection = false } }     // the import sheet is next
        .onChange(of: router.server, initial: true) { _, name in
            guard let name else { return }
            router.server = nil
            guard store.server(name) != nil else { return }
            settings = false; protection = false
            choose(name)
        }
        .onAppear { chosen = store.prefs.string(forKey: "chosenServer") ?? ""; openRequestedScreen() }
        .onChange(of: chosen) { store.prefs.set(chosen, forKey: "chosenServer") }
    }

    private func choose(_ name: String) {
        chosen = name
        column = .detail
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ServersSummary()
                #if VPNSYNC_TUNNEL
                ThisDeviceCard()
                #endif
                ForEach(store.servers) { s in
                    if let live = store.live[s.name] {
                        Button { choose(s.name) } label: { ServerCard(server: s, live: live) }
                            .buttonStyle(.plain)
                            .overlay { if s.name == current && sizeClass != .compact { RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.accentColor, lineWidth: 2) } }
                            .hoverEffect(.highlight)
                            .accessibilityAddTraits(s.name == current ? .isSelected : [])
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .sampleBar()
        .scrollIndicators(.never)
        .background(Backdrop())
        .navigationTitle("VPN Sync")
        .navigationBarTitleDisplayMode(Sample.chosen ? .inline : .automatic)      // the sample bar sits right below
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { protection = true } label: { Image(systemName: "checkmark.shield") }
                    .accessibilityLabel("Am I Protected?")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { settings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        .refreshable { for l in store.live.values { l.restart() } }
        .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 420)
    }

    /// Test hook (DEBUG): -screen ServerName shows that server at launch, -screen settings opens Settings.
    private func openRequestedScreen() {
        #if DEBUG
        let s = UserDefaults.standard.string(forKey: "screen")
        if s == "settings" { settings = true }
        if s == "protected" { protection = true }
        if let s, store.server(s) != nil { choose(s) }
        #endif
    }
}
