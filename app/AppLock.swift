// The app lock (Settings → General → Lock VPN Sync, off until it's turned on). With it on, the windows ask for Touch ID,
// an Apple Watch or the Mac's password (LocalAuthentication) before they show anything again: when the app opens, after the
// Mac was locked, asleep or switched to another user, after some minutes without use, and after Lock VPN Sync Now.
// While it's locked every window of the app is put away (ordered out) with the sheets and questions on it, so nothing of
// them is on screen, in the Dock's picture of a minimised window or in what a screen reader reads, and a window of the
// lock's own stands where the main one was. The menu bar panel shows the lock, the number in the menu bar goes, the menus'
// commands are greyed out, and a window that comes up anyway (the Dock, ⌘,) is put away as it comes. The roots of the
// windows have LockGate as well, so what is drawn in the moment before that is the lock, not the servers.
// What the app does by itself goes on: watching, notifications (which name devices, as before), limits and backups.
// It covers the app's windows only and encrypts nothing: the vpn-sync command and the files in ~/.config/vpn-sync aren't
// behind it, and whoever can use this Mac's account can read those, or turn the lock off in the app's saved settings.
import SwiftUI
import AppKit
import LocalAuthentication

@MainActor
final class AppLock: ObservableObject {
    static let shared = AppLock()
    /// Locked after this many minutes without use: the choices, and the one it starts with.
    static let choices = [1, 5, 15, 60]
    static let defaultMinutes = 15

    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: "lockApp")
    @Published var minutes = AppLock.savedMinutes() {
        didSet { UserDefaults.standard.set(minutes, forKey: "lockAfterMinutes") }
    }
    @Published private(set) var locked = false
    /// The system's question is up (Touch ID, the password): a second one isn't asked for meanwhile.
    @Published private(set) var asking = false
    /// Why the last question didn't unlock (nil after Cancel), under the Unlock button.
    @Published private(set) var problem: String?
    /// Why the lock wasn't turned on or off, in Settings.
    @Published private(set) var settingsProblem: String?

    /// Goes up at each lock: an answer to a question asked before it doesn't open the app (the Mac slept with it up).
    private var generation = 0
    private var context: LAContext?
    private var lastUse = AppLock.clock()
    /// The windows put away, to be put back in the same order.
    private var putAway: [Weak<NSWindow>] = []
    private var lockWindow: NSWindow?
    /// Menus open now (a row's menu, the menu bar's): closed when it locks.
    private var menus: [Weak<NSMenu>] = []
    /** While locked: looks at the windows four times a second (one can come up without telling: ⌘, or the Dock's icon while the app is behind). */
    private var sweeping: Timer?
    /// Opens the main window when there is none (SwiftUI's openWindow, from the menu bar's label, there all the time).
    var openMain: (() -> Void)?
    /// What the windows put away hold, hidden until it's unlocked.
    private var hidden: [Weak<NSView>] = []
    /// The windows left minimised, with the lock as their picture in the Dock.
    private var minimised: [Weak<NSWindow>] = []
    private var started = false

    private final class Weak<T: AnyObject> { weak var it: T?; init(_ it: T) { self.it = it } }

    private static func savedMinutes() -> Int {
        let v = UserDefaults.standard.integer(forKey: "lockAfterMinutes")
        return choices.contains(v) ? v : defaultMinutes
    }

    /// Seconds on a clock that goes on while the Mac sleeps and that setting the Mac's clock doesn't move (on macOS
    /// CLOCK_MONOTONIC counts sleep too): the time without use can't be stretched or reset by changing the date.
    nonisolated static func clock() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9 }

    // MARK: watching

    /// At launch (AppDelegate): locked from the start when it's on, then watching for what locks it.
    func start() {
        guard !started else { return }
        started = true
        if enabled {
            lock()
            // (a window SwiftUI opens at launch comes up a moment later and is put away with the lock over it; when none
            // does, as after quitting while locked, which macOS remembers as no window open, the lock shows by itself)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated {
                    let me = AppLock.shared
                    guard me.locked, me.lockWindow?.isVisible != true else { return }
                    me.showLockWindow(activate: NSApp.isActive)
                }
            }
        }
        // use: a key or a click that reaches the app (a local monitor sees only the app's own events)
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { e in
            MainActor.assumeIsolated { AppLock.shared.used() }
            return e
        }
        // (in .common, so it also fires while a menu is open or a question is waiting)
        let idle = Timer(timeInterval: 5, repeats: true) { _ in MainActor.assumeIsolated { AppLock.shared.lookIdle() } }
        RunLoop.main.add(idle, forMode: .common)
        // the Mac goes to sleep, its screens do, or another user is switched to
        for n in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { AppLock.shared.lock() } }
        }
        // the screen is locked (⌃⌘Q, the screen saver that asks for the password)
        for n in ["com.apple.screenIsLocked", "com.apple.screensaver.didstart"] {
            DistributedNotificationCenter.default().addObserver(forName: Notification.Name(n), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AppLock.shared.lock() }
            }
        }
        // a window that comes on screen or to the front while locked: the Dock's icon, ⌘, , a file opened with the app
        for n in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didChangeOcclusionStateNotification,
                  NSWindow.didDeminiaturizeNotification, NSWindow.didExposeNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { note in
                let w = note.object as? NSWindow
                MainActor.assumeIsolated { if let w { AppLock.shared.came(w) } }
            }
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
            let menu = note.object as? NSMenu
            MainActor.assumeIsolated {
                guard let menu else { return }
                AppLock.shared.menus.removeAll { $0.it == nil || $0.it === menu }
                AppLock.shared.menus.append(Weak(menu))
            }
        }
    }

    /// A key or a click in the app.
    func used() { if !locked { lastUse = Self.clock() } }

    private var idleSeconds: Double {
        #if UI_TEST_HOOKS
        if let s = Double(ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_IDLE"] ?? "") { return s }
        #endif
        return Double(minutes) * 60
    }

    private func lookIdle() {
        guard enabled, !locked, Self.clock() - lastUse >= idleSeconds else { return }
        lock()
    }

    // MARK: locking

    /// Locks now (when the lock is on): the question that's up goes, and every window is put away.
    func lock() {
        guard enabled else { return }
        generation += 1
        context?.invalidate()           // (the system's question closes; its answer wouldn't count)
        context = nil
        asking = false
        problem = nil
        locked = true
        for m in menus { m.it?.cancelTrackingWithoutAnimation() }
        menus = []
        // (a question the app waits on, an alert or a Save panel that names a server: answered as Cancel)
        if NSApp.modalWindow != nil { NSApp.abortModal() }
        // (front to back, so they go back in the same order; then the minimised ones)
        let all = (NSApp.orderedWindows + NSApp.windows.filter { !NSApp.orderedWindows.contains($0) })
            .filter { $0 !== lockWindow && !Self.menuBarItem($0) && $0 !== NSApp.modalWindow }
        let onScreen = all.filter { $0.isVisible && $0.sheetParent == nil && $0.styleMask.contains(.titled) && !Self.panel($0) }
        if let front = onScreen.first(where: \.isMainWindow) ?? onScreen.first { showLockWindow(over: front) }
        for w in all {
            if Self.panel(w) { if w.isVisible { w.orderOut(nil) }; continue }
            if w.isVisible || w.isMiniaturized { putAway(w) }
        }
        if sweeping == nil {
            let t = Timer(timeInterval: 0.25, repeats: true) { _ in
                MainActor.assumeIsolated { for w in NSApp.windows where w.isVisible { AppLock.shared.came(w) } }
            }
            RunLoop.main.add(t, forMode: .common)
            sweeping = t
        }
    }

    /// A window came on screen or to the front: while locked only the lock's own, the menu bar's, a menu and a question
    /// the app waits on (Quit while working; one that was up when it locked was cancelled then) may be there.
    private func came(_ w: NSWindow) {
        guard locked, w.isVisible, w !== lockWindow, !Self.menuBarItem(w), !Self.panel(w), !Self.menuOrTip(w), w !== NSApp.modalWindow else { return }
        var top = w
        while let p = top.sheetParent { top = p }
        if top.sheetParent == nil, top.styleMask.contains(.titled), top.isVisible { showLockWindow(over: top) }
        putAway(w)
    }

    /// Orders a window out with the sheets on it, and keeps it to put back (a titled one: not a tooltip or a menu).
    private func putAway(_ w: NSWindow) {
        var top = w
        while let p = top.sheetParent { top = p }
        if top.styleMask.contains(.titled), !putAway.contains(where: { $0.it === top }) { putAway.append(Weak(top)) }
        var all = [w, top], s = top.attachedSheet
        while let sheet = s { all.append(sheet); s = sheet.attachedSheet }
        for x in all {
            // (a sheet that stayed when its window went goes too; and what each holds is hidden, so that nothing of it is
            // drawn or offered to a screen reader even from a window that's off screen: the main window's own is under
            // the lock's cover already, a sheet's isn't)
            if x.isVisible { x.orderOut(nil) }
            if let v = x.contentView, !v.isHidden { v.isHidden = true; hidden.append(Weak(v)) }
            // (a minimised one stays in the Dock, which can't be helped without showing it; its picture there becomes the lock's.
            // Opened from the Dock, it comes on screen and is put away then, with the lock where it was.)
            if x.isMiniaturized { x.miniwindowImage = Self.dockPicture; minimised.append(Weak(x)) }
        }
    }

    /// What the Dock shows for a minimised window while locked: a lock, not a picture of the window.
    static let dockPicture = NSImage(size: NSSize(width: 256, height: 256), flipped: false) { r in
        NSColor(white: 0.16, alpha: 1).setFill()
        NSBezierPath(roundedRect: r.insetBy(dx: 8, dy: 8), xRadius: 36, yRadius: 36).fill()
        if let lock = Lucide.nsImage("lock", size: 96) {
            let white = NSImage(size: lock.size, flipped: false) { b in lock.draw(in: b); NSColor.white.set(); b.fill(using: .sourceAtop); return true }
            white.draw(in: NSRect(x: 80, y: 80, width: 96, height: 96))
        }
        return true
    }

    /// The lock's own window, where [w] is, just in front of it (so it doesn't jump over other apps' windows).
    func showLockWindow(over w: NSWindow? = nil, activate: Bool = true) {
        let lw = lockWindow ?? makeLockWindow()
        if let w {
            lw.setFrame(w.frame, display: false)
            lw.order(.above, relativeTo: w.windowNumber)
            if w.isKeyWindow || NSApp.isActive { lw.makeKey() }
        } else {
            if !lw.isVisible { lw.center() }
            if activate { NSApp.activate(ignoringOtherApps: true); lw.makeKeyAndOrderFront(nil) } else { lw.orderFront(nil) }
        }
    }

    private func makeLockWindow() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 780),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "VPN Sync"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden                 // (as the main window's)
        w.isReleasedWhenClosed = false
        w.identifier = NSUserInterfaceItemIdentifier("lock")
        w.isRestorable = false           // (macOS remembers the windows that were open; not this one, see AppDelegate)
        w.minSize = NSSize(width: 360, height: 320)
        w.contentView = NSHostingView(rootView: Themed { LockScreen() })
        lockWindow = w
        return w
    }

    /// The app's item in the menu bar (its button): never put away.
    static func menuBarItem(_ w: NSWindow) -> Bool { w.className.contains("StatusBarWindow") }
    /// A menu that's open (the menu bar's, to quit while locked) or a tooltip: the system's, nothing of the servers' (a
    /// menu of the app's that was open when it locked is closed then).
    static func menuOrTip(_ w: NSWindow) -> Bool {
        w.level.rawValue >= NSWindow.Level.popUpMenu.rawValue || w.className.contains("Menu") || w.className.contains("ToolTip")
    }
    /// The menu bar's panel (and the tests' window of it): it shows the lock itself while locked (LockGate), so it may open.
    static func panel(_ w: NSWindow) -> Bool { w.className.contains("MenuBarExtra") || w.identifier?.rawValue == "panel-preview" }

    // MARK: unlocking

    /// The Unlock button: the system's question, then the windows as they were.
    func unlock() {
        guard locked else { return }
        ask(String(localized: "show your servers")) { [self] ok, why in
            if ok { open() } else { problem = why }
        }
    }

    private func open() {
        locked = false
        sweeping?.invalidate()
        sweeping = nil
        problem = nil
        lastUse = Self.clock()
        for v in hidden { v.it?.isHidden = false }
        hidden = []
        for w in minimised { w.it?.miniwindowImage = nil }
        minimised = []
        let back = putAway.compactMap(\.it).filter { !$0.isMiniaturized }
        putAway = []
        let lw = lockWindow
        for w in back.reversed() {
            if let lw, lw.isVisible { w.order(.below, relativeTo: lw.windowNumber) } else { w.orderFront(nil) }
        }
        if let main = back.first(where: { $0.canBecomeMain }) {
            if let lw, lw.isVisible { main.setFrame(lw.frame, display: false) }
            if NSApp.isActive || lw?.isKeyWindow == true { main.makeKeyAndOrderFront(nil) }
        }
        let alone = lw?.isVisible == true && !back.contains(where: { $0.canBecomeMain })
        lw?.orderOut(nil)
        // (the lock stood alone, with no window of the app's behind it: the main one opens, as the menu bar's Open does)
        if alone { openMain?() }
    }

    /// Asks the system (Touch ID, an Apple Watch, the Mac's password). [done] hears the answer only if nothing locked the
    /// app meanwhile, and a second question isn't asked while one is up.
    private func ask(_ reason: String, _ done: @escaping @MainActor (Bool, String?) -> Void) {
        guard !asking else { return }
        asking = true
        problem = nil
        let gen = generation
        let answered: @MainActor (Bool, String?) -> Void = { [self] ok, why in
            guard gen == generation else { return }
            asking = false
            context = nil
            done(ok, why)
        }
        #if UI_TEST_HOOKS
        // (tests: VPNSYNC_PREVIEW_UNLOCK=yes|no|fail|slow stands in for the system's question, which is never raised by them;
        // "yes,no" answers the questions in turn, the last one again after that)
        if let all = Self.standIn {
            let answers = all.components(separatedBy: ",")
            let answer = answers[min(Self.asked, answers.count - 1)]
            Self.asked += 1
            fputs("ASKED\tunlock\n", stderr)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: answer == "slow" ? 4_000_000_000 : 300_000_000)
                answered(answer == "yes" || answer == "slow", answer == "fail" ? String(localized: "Not unlocked: \("Authentication failed.")") : nil)
            }
            return
        }
        #endif
        let ctx = LAContext()
        context = ctx
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, error in
            let why = ok ? nil : Self.why(error)
            Task { @MainActor in answered(ok, why) }
        }
    }

    /// What to say when the question didn't unlock: nothing for a Cancel (or the lock closing it).
    nonisolated static func why(_ error: Error?) -> String? {
        guard let e = error as? LAError else { return error.map { String(localized: "Not unlocked: \($0.localizedDescription)") } }
        switch e.code {
        case .userCancel, .appCancel, .systemCancel, .userFallback: return nil
        case .passcodeNotSet: return noPassword
        default: return String(localized: "Not unlocked: \(e.localizedDescription)")
        }
    }

    nonisolated static var noPassword: String {
        String(localized: "This Mac's account has no password, so there's nothing to unlock VPN Sync with. Set one in System Settings → Users & Groups.")
    }

    #if UI_TEST_HOOKS
    private static var asked = 0
    private static var standIn: String? {
        ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_UNLOCK"] ?? (Outside.recorded ? "yes" : nil)
    }
    #endif

    // MARK: Settings

    /// Why the lock can't be turned on here (this Mac's account has no password), or nil.
    func unavailable() -> String? {
        #if UI_TEST_HOOKS
        if Self.standIn == "nopassword" { return Self.noPassword }
        #endif
        var e: NSError?
        if LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &e) { return nil }
        if let e, e.domain == LAErrorDomain, e.code != LAError.passcodeNotSet.rawValue { return e.localizedDescription }
        return Self.noPassword
    }

    func turnOn() {
        settingsProblem = unavailable()
        guard settingsProblem == nil else { return }
        enabled = true
        UserDefaults.standard.set(true, forKey: "lockApp")
        lastUse = Self.clock()
    }

    /// Turning it off asks too: whoever is at an unlocked Mac can't take the lock away without the password.
    func turnOff() {
        guard enabled, !locked else { return }
        settingsProblem = nil
        ask(String(localized: "turn off the app lock")) { [self] ok, why in
            if ok { enabled = false; UserDefaults.standard.set(false, forKey: "lockApp") } else { settingsProblem = why }
        }
    }

    /// Returns once the app isn't locked: for a question that names servers, asked by work that went on while it locked.
    func whenOpen() async {
        while locked { try? await Task.sleep(nanoseconds: 500_000_000) }
    }
}

// MARK: - Views

/// On the root of each window (the main one, Settings, the menu bar panel): while locked what's in it is neither drawn
/// nor in what a screen reader reads, and nothing in it can be clicked or reached by a key; the lock is shown instead.
/// What was typed or chosen stays for when it's unlocked. The menu bar panel (compact) keeps nothing: it's the small
/// lock alone, so the panel isn't as tall as the servers it hides.
struct LockGate: ViewModifier {
    @ObservedObject private var lock = AppLock.shared
    var compact = false
    @ViewBuilder func body(content: Content) -> some View {
        if compact {
            if lock.locked { LockScreen(compact: true).frame(width: 300) } else { content }
        } else {
            content
                .opacity(lock.locked ? 0 : 1)
                .disabled(lock.locked)
                .allowsHitTesting(!lock.locked)
                .accessibilityHidden(lock.locked)
                .overlay { if lock.locked { LockScreen() } }
        }
    }
}

extension View {
    func lockGate(compact: Bool = false) -> some View { modifier(LockGate(compact: compact)) }
}

/// "VPN Sync is locked" and Unlock (Return presses it).
struct LockScreen: View {
    @ObservedObject private var lock = AppLock.shared
    var compact = false
    var body: some View {
        VStack(spacing: compact ? 12 : 16) {
            LucideIcon("lock", size: compact ? 30 : 44)
            Text("VPN Sync is locked").font(.system(compact ? .headline : .title3, design: .rounded).weight(.semibold))
            Button("Unlock") { lock.unlock() }
                .keyboardShortcut(.defaultAction)
                .glassButton(prominent: true)
                .disabled(lock.asking)
            if let p = lock.problem {
                Text(p).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 320)
            }
        }
        .padding(compact ? 20 : 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { if !compact { Backdrop().ignoresSafeArea() } }
    }
}

/// Settings → General: the lock, how long without use, and what it is and isn't.
struct LockSettings: View {
    @ObservedObject private var lock = AppLock.shared
    @State private var unavailable: String?
    var body: some View {
        Toggle("Lock VPN Sync", isOn: Binding(get: { lock.enabled }, set: { $0 ? lock.turnOn() : lock.turnOff() }))
            .disabled(lock.asking || (!lock.enabled && unavailable != nil))
            .onAppear { unavailable = lock.unavailable() }
        Picker("Lock after", selection: $lock.minutes) {
            ForEach(AppLock.choices, id: \.self) { n in
                Text(n == 1 ? "1 minute" : n == 5 ? "5 minutes" : n == 15 ? "15 minutes" : "1 hour").tag(n)
            }
        }.menuInk()
        .disabled(!lock.enabled)
        Text("Asks for Touch ID, an Apple Watch or this Mac's password when VPN Sync opens, after the Mac was locked or asleep, and after the time above without use. While it's locked, its windows and the menu bar show nothing of your servers; watching, notifications, limits and backups go on, and notifications still name devices.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Text("It covers the app, and encrypts nothing: the vpn-sync command and the files in ~/.config/vpn-sync aren't behind it.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if let why = lock.settingsProblem ?? (lock.enabled ? nil : unavailable) {
            Text(why).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// App menu → Lock VPN Sync Now, while the lock is on.
struct LockNowButton: View {
    @ObservedObject private var lock = AppLock.shared
    var body: some View {
        if lock.enabled {
            Button("Lock VPN Sync Now") { lock.lock() }.disabled(lock.locked)
        }
    }
}
