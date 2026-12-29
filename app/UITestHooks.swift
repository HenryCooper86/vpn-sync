// UI-test and screenshot preview hooks. Compiled into the app only when built with
// `-DUI_TEST_HOOKS` (e.g. `tests/test_app_buttons.py` or `app/build.sh --ui-test-hooks`).
import SwiftUI
import AppKit

#if UI_TEST_HOOKS

/// Test hook: with VPNSYNC_PANEL_PREVIEW set, also show the menu bar panel in an ordinary
/// window so it can be screenshotted without clicking the menu bar.
@MainActor
func openPanelPreviewIfRequested(_ m: Model) {
    guard ProcessInfo.processInfo.environment["VPNSYNC_PANEL_PREVIEW"] != nil else { return }
    openPanelPreview(m)
}

@MainActor
func openPanelPreview(_ m: Model) {
    let host = NSHostingView(rootView: Themed { MenuBarPanel(m: m).environmentObject(m) })
    let w = NSWindow(contentRect: NSRect(x: 80, y: 120, width: 410, height: 520),
                     styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    w.title = "Menu bar panel preview"
    w.identifier = NSUserInterfaceItemIdentifier("panel-preview")     // (shows the lock itself while locked, as the panel does: AppLock)
    w.titlebarAppearsTransparent = true
    w.contentView = host
    w.isReleasedWhenClosed = false
    w.makeKeyAndOrderFront(nil)
    panelPreviewWindow = w
}
@MainActor var panelPreviewWindow: NSWindow?

/// Test hook: VPNSYNC_PREVIEW=settings|servers|addserver|edit|add|batch|qr|limit|report|subscription|people|label|person|cap|hours|places|tv|tvservers|
/// setuplink|split|rekey|backups|restore|doctor|history|reference|stop|static|completion|guestpass|fleet|privacy|audit|provision|multilinks opens that window or sheet (or asks that question, or
/// does what that Tools item does) a few seconds after launch, for screenshots without clicking. VPNSYNC_PREVIEW_SECOND=PORT: Change Ports… with
/// a second OpenVPN port as if typed. VPNSYNC_PREVIEW=menu with VPNSYNC_PREVIEW_MENU="Tools>Command Reference…": that item of the menu bar
/// is chosen as a click chooses it, and the menu's items are written to stderr. VPNSYNC_PREVIEW=press with VPNSYNC_PREVIEW_PRESS="Check;Sync Now":
/// each named control of the app's windows is pressed in turn, as a click presses it (through the app's own accessibility, so nothing else on the
/// Mac is touched); the controls there are written to stderr first, and again after each press. A step "choose:Item" (or "choose:Submenu > Item")
/// chooses that item of the menu the press before it opened, "bar:Tools > Item" one of the menu bar, "panel" opens what the app's item in the menu bar shows in a window of its own, "narrow" makes the main window as narrow as it goes, "wide" 1280 wide and "frame:X,Y,W,H" puts it there at that size ("frame:X,Y,0,0" moves every window there as it is), "Field=text" types into a field, and "Name#2" is the second control of that name. tests/test_app_buttons.py runs on this.
@MainActor
func openSheetPreviewIfRequested(_ m: Model) {
    guard let what = ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW"] else { return }
    Task { @MainActor in
        try? await Task.sleep(nanoseconds: 7_000_000_000)
        switch what {
        case "settings":
            NotificationCenter.default.post(name: .vpnSyncOpenSettings, object: nil)
        case "servers": m.showServers = true
        case "tvservers":               // (from Settings, whose window a hook can't press in: in one of its own here)
            let w = NSWindow(contentViewController: NSHostingController(rootView: SendToTVSheet(manage: true).environmentObject(m)))
            w.title = "Send Servers to TV"; w.isReleasedWhenClosed = false; w.orderFront(nil)
        case "addserver": m.showAddServer = true
        case "edit": m.editServer = m.server
        case "add": m.showAddDevice = true
        case "batch": m.showBatchAdd = true
        case "qr": m.qrDevice = m.devices.first { $0.hasQR }
        case "ports": m.portsTarget = PortsTarget(server: m.server)
        case "install": m.installServer = m.server
        case "subscription":
            if let d = m.devices.first?.name { m.subscriptionTarget = SubscriptionTarget(server: m.server, device: d) }
        case "label", "person", "cap", "hours", "places", "setuplink", "auto", "split", "sites", "two", "tv":
            let kinds: [String: DeviceSheetTarget.Kind] = ["label": .label, "person": .person, "cap": .cap, "hours": .hours, "places": .places, "setuplink": .setupLink, "auto": .auto, "split": .split, "sites": .sites, "two": .two, "tv": .tv]
            if let d = ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_DEVICE"] ?? m.devices.first?.name { m.open(kinds[what] ?? .label, d) }
        case "people": m.open(.people)
        case "guestpass": m.showGuestPass = true
        case "fleet": m.showFleet = true
        case "protected": m.showProtection = true
        case "privacy": m.showPrivacy = true
        case "home": m.showHome = true
        case "disguise": m.showDisguise = true
        case "audit": m.privacyTab = .security; m.showPrivacy = true
        case "provision": m.showProvision = true
        case "multilinks": m.showMultiLinks = true
        case "rekey": m.confirmRekey = (ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_DEVICE"] ?? m.devices.first?.name).map { DevicesTarget(server: m.server, names: [$0]) }
        case "backups", "restore":      // with VPNSYNC_SETTINGS_TAB=backups
            NotificationCenter.default.post(name: .vpnSyncOpenSettings, object: nil)
        case "addons": m.addonsTarget = PortsTarget(server: m.server)
        case "doctor", "history", "reference": m.toolSheet = ToolSheet(rawValue: what)
        case "stop": await m.askWithPlan(ServiceAction(server: m.server, vpn: "instance", action: "stop"))
        case "static": await m.askWithPlan(ServiceAction(server: m.server, vpn: "staticip", action: "static"))
        case "completion": await m.setUpCompletion()
        case "press":
            // (what a screen reader sets on an app it reads; asked by name, as the old call for it is on its way out)
            @MainActor func enhanced(_ on: Bool) { _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: on), with: "AXEnhancedUserInterface") }
            @MainActor func children(_ e: AnyObject) -> [AnyObject] {
                guard e.responds(to: NSSelectorFromString("accessibilityChildren")) else { return [] }
                return (e.perform(NSSelectorFromString("accessibilityChildren"))?.takeUnretainedValue() as? [AnyObject]) ?? []
            }
            @MainActor func text(_ e: AnyObject, _ what: String) -> String {
                guard e.responds(to: NSSelectorFromString(what)) else { return "" }
                return (e.perform(NSSelectorFromString(what))?.takeUnretainedValue() as? String) ?? ""
            }
            // (what is on top first, a question over a sheet over its window, and each in the order it is on screen; a menu button that
            // (or a choice, switch or field) that doesn't say its name here has the words written before it, or is "Menu after" the control before it)
            @MainActor func controls() -> [(name: String, role: String, element: AnyObject)] {
                func above(_ w: NSWindow) -> Int { var n = 0, p = w.sheetParent; while let q = p { n += 1; p = q.sheetParent }; return n }
                let windows = NSApp.windows.filter { $0.isVisible }.sorted { above($0) > above($1) }
                var out: [(String, String, AnyObject)] = [], stack: [(AnyObject, Int)] = windows.reversed().map { ($0, 0) }, said = ""
                while let (e, depth) = stack.popLast(), out.count < 4000 {
                    if depth > 0, e is NSWindow { continue }
                    let role = text(e, "accessibilityRole")
                    var name = [text(e, "accessibilityLabel"), text(e, "accessibilityTitle"), text(e, "accessibilityPlaceholderValue"), text(e, "accessibilityHelp")].first { !$0.isEmpty } ?? ""
                    // (a menu button says what it is for where it has that: its own name is there on some versions of macOS only)
                    if role == "AXMenuButton", !text(e, "accessibilityHelp").isEmpty { name = text(e, "accessibilityHelp") }
                    let unnamed = ["AXMenuButton": "Menu", "AXPopUpButton": "Choice", "AXCheckBox": "Switch", "AXTextField": "Field", "AXIncrementor": "Stepper"]
                    if role == "AXStaticText" { said = [text(e, "accessibilityValue"), text(e, "accessibilityLabel")].first { !$0.isEmpty } ?? "" }
                    if name.isEmpty, let kind = unnamed[role] {
                        if !said.isEmpty { name = said } else if let before = out.last { name = kind + " after " + before.0 }
                    }
                    if ["AXButton", "AXMenuButton", "AXCheckBox", "AXPopUpButton", "AXRadioButton", "AXMenuItem", "AXTextField", "AXDisclosureTriangle", "AXIncrementor"].contains(role), !name.isEmpty { out.append((name, role, e)); said = "" }
                    if depth < 60 { stack += children(e).reversed().map { ($0, depth + 1) } }
                }
                return out
            }
            // (a window taller than the screen, as on the small one of a Mac nobody sits at, has its foot where nothing can be clicked: it is
            // made to fit, and what it then has out of view is scrolled to. VPNSYNC_PREVIEW_HEIGHT=500: as if the screen were that tall)
            @MainActor func fit() {
                for w in NSApp.windows where w.isVisible && w.sheetParent == nil && w.styleMask.contains(.titled) {
                    guard let room = w.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { continue }
                    let tall = min(Double(ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_HEIGHT"] ?? "") ?? room.height, room.height)
                    var f = w.frame
                    if f.height > tall { f.origin.y += f.height - tall; f.size.height = tall }
                    if f.minY < room.minY { f.origin.y = room.minY }
                    if f.maxY > room.maxY { f.origin.y = room.maxY - f.height }
                    if f != w.frame { w.setFrame(f, display: true) }
                }
            }
            fit()
            // (the app's own accessibility, asked from inside it: SwiftUI builds its part once this is set)
            enhanced(true)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            // (a menu that opens, a button's or a row's: kept, so its items can be listed and chosen as a click chooses them)
            final class Opened: @unchecked Sendable { var menu: NSMenu? }
            let opened = Opened()
            final class PressOpens { var yes = true }
            let pressOpens = PressOpens()
            // (told at once, where the menu opens: one opened by a click holds everything queued for later until it is closed)
            let watching = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
                MainActor.assumeIsolated {
                    guard let m = n.object as? NSMenu, m !== NSApp.mainMenu else { return }
                    opened.menu = m
                }
            }
            defer { NotificationCenter.default.removeObserver(watching) }
            @MainActor func items(_ m: NSMenu, _ under: String = "") -> [(name: String, menu: NSMenu, at: Int)] {
                m.update()
                var out: [(String, NSMenu, Int)] = []
                for (i, item) in m.items.enumerated() where !item.isSeparatorItem && !item.title.isEmpty {
                    if let sub = item.submenu { out += items(sub, under + item.title + " > ") }
                    else { out.append((under + item.title + (item.isEnabled ? "" : " (off)"), m, i)) }
                }
                return out
            }
            @MainActor func list() { fputs("CONTROLS\t" + controls().map { "\($0.name.replacingOccurrences(of: "\n", with: " ")) [\($0.role.dropFirst(2))]" }.joined(separator: "\t") + "\n", stderr) }
            @MainActor func settle() async {
                try? await Task.sleep(nanoseconds: 1_700_000_000)
                fit()
                try? await Task.sleep(nanoseconds: 300_000_000)
                // (a window that opened since: asked for its part too)
                enhanced(false)
                enhanced(true)
                try? await Task.sleep(nanoseconds: 700_000_000)
                if let m = opened.menu { fputs("ITEMS\t" + items(m).map(\.name).joined(separator: "\t") + "\n", stderr) }
                list()
            }
            list()
            // (what a step names may be on its way, a sheet that is opening or a row a command is still filling: looked for again for a while)
            @MainActor func awaited<T>(_ find: () -> T?) async -> T? {
                for _ in 0..<12 {
                    if let found = find() { return found }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    enhanced(false); enhanced(true)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                return find()
            }
            // (a control further down a list than the window shows is scrolled to first, as a person scrolls to it: true when something moved)
            @MainActor func reveal(_ e: AnyObject) async -> Bool {
                guard e.responds(to: NSSelectorFromString("accessibilityFrame")), let f = ((e as? NSObject)?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue, f.width > 0 else { return false }
                func scrolls(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrolls) }
                var moved = false
                for w in NSApp.windows where w.isVisible {
                    for area in w.contentView.map(scrolls) ?? [] {
                        guard let doc = area.documentView else { continue }
                        let shown = w.convertToScreen(area.convert(area.bounds, to: nil)), there = doc.convert(w.convertFromScreen(f), from: nil)
                        guard shown.minX <= f.midX, f.midX <= shown.maxX, doc.bounds.intersects(there), !area.documentVisibleRect.contains(there) else { continue }
                        doc.scrollToVisible(there.insetBy(dx: 0, dy: -14)); moved = true
                    }
                }
                if moved { try? await Task.sleep(nanoseconds: 700_000_000); enhanced(false); enhanced(true); try? await Task.sleep(nanoseconds: 400_000_000) }
                return moved
            }
            for step in (ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_PRESS"] ?? "").components(separatedBy: ";") where !step.isEmpty {
                // "choose:Item" or "choose:Submenu > Item": that item of the menu the last press opened
                if step.hasPrefix("choose:") {
                    let want = String(step.dropFirst(7))
                    if let it = await awaited({ opened.menu.flatMap { m in items(m).first { $0.name == want } } }), let m = opened.menu {
                        m.cancelTrackingWithoutAnimation(); try? await Task.sleep(nanoseconds: 300_000_000)
                        it.menu.performActionForItem(at: it.at); fputs("CHOSEN\t\(want)\n", stderr)
                    } else { opened.menu?.cancelTrackingWithoutAnimation(); fputs("NOITEM\t\(want)\n", stderr) }
                    opened.menu = nil
                    await settle(); continue
                }
                // "panel": what the app's item in the menu bar shows, in a window of its own (the item itself answers only the real mouse)
                if step == "panel" { openPanelPreview(m); fputs("PRESSED\tpanel\n", stderr); await settle(); continue }
                // "narrow": the main window as narrow as it goes (the servers then don't fit in the title bar as pills, and are one menu there)
                if step == "narrow" {
                    for w in NSApp.windows where w.isVisible && w.sheetParent == nil && w.styleMask.contains(.titled) && w.contentMinSize.width > 0 {
                        var f = w.frame; f.size.width = w.frameRect(forContentRect: NSRect(origin: .zero, size: w.contentMinSize)).width
                        w.setFrame(f, display: true)
                    }
                    fputs("PRESSED\tnarrow\n", stderr); await settle(); continue
                }
                // "wide": the main window 1280 wide, past the edge of a small screen if it has to be (rows then have Pause and Limit; a new
                // window is that wide only where the screen is)
                if step == "wide" {
                    for w in NSApp.windows where w.isVisible && w.sheetParent == nil && w.styleMask.contains(.titled) && w.contentMinSize.width > 0 && w.frame.width < 1280 {
                        var f = w.frame; f.size.width = 1280
                        w.setFrame(f, display: true)
                    }
                    fputs("PRESSED\twide\n", stderr); await settle(); continue
                }
                // "frame:X,Y,W,H": the main window there and that large, for pictures (on a second display that draws at twice the
                // size, the pictures are twice as sharp; a saved frame is moved back to the main display when the window opens)
                if step.hasPrefix("frame:") {
                    let n = step.dropFirst(6).components(separatedBy: ",").compactMap { Double($0) }
                    if n.count == 4 {
                        // (0 for the width and the height: every window goes there as large as it is, the menu bar panel's preview too)
                        let move = n[2] <= 0 && n[3] <= 0
                        for w in NSApp.windows where w.isVisible && w.sheetParent == nil && w.styleMask.contains(.titled) && (move || w.contentMinSize.width > 0) {
                            w.setFrame(NSRect(x: n[0], y: n[1], width: move ? w.frame.width : n[2], height: move ? w.frame.height : n[3]), display: true)
                        }
                    }
                    fputs("PRESSED\t\(step)\n", stderr); await settle(); continue
                }
                // "syncing:Tokyo": that server's background sync goes on for 20 seconds from now; "server:Frankfurt": that server is chosen
                // as the menu bar's panel chooses it, also while a question or a sheet is open
                if step.hasPrefix("syncing:") || step.hasPrefix("server:") {
                    let s = step.components(separatedBy: ":")[1]
                    if step.hasPrefix("server:") { m.selectServer(s) }
                    else { m.recovering.insert(s); Task { try? await Task.sleep(nanoseconds: 20_000_000_000); m.recovering.remove(s) } }
                    fputs("PRESSED\t\(step)\n", stderr); await settle(); continue
                }
                // the app lock (tests/test_app_lock.py): "lock" as Lock VPN Sync Now does it, "sleep" and "switch" as the Mac going to sleep
                // and another user being switched to tell it (told to this app only), "reopen" as a click on the Dock's icon, "openfile" as
                // a file opened with the app, "minimise" and "unminimise" the main window, "wait:N" N seconds without use, "look" what is
                // there, "picture:NAME" each window as a picture
                if let done = await lockStep(step) { fputs("PRESSED\t\(step)\(done)\n", stderr); await settle(); continue }
                // "bar:Tools > Check Setup…": that item of the menu bar
                if step.hasPrefix("bar:") {
                    let path = step.dropFirst(4).components(separatedBy: " > ")
                    if path.count == 2, let menu = NSApp.mainMenu?.items.first(where: { $0.title == path[0] })?.submenu {
                        menu.update()
                        if let i = menu.items.firstIndex(where: { $0.title == path[1] }) { menu.performActionForItem(at: i); fputs("CHOSEN\t\(path[1])\n", stderr) }
                        else { fputs("NOITEM\t\(path[1])\n", stderr) }
                    } else { fputs("NOMENU\t\(step)\n", stderr) }
                    await settle(); continue
                }
                // "Field=text": typed into that field
                // (and "Name#2": the second control of that name)
                // (and "This|That": whichever of the names is there, as a control goes by one name on one version of macOS and another on the next)
                let typed = step.components(separatedBy: "="), name = typed[0]
                let names: [(name: String, nth: Int)] = name.components(separatedBy: "|").map { a in
                    let n = a.components(separatedBy: "#"); return n.count == 2 ? (n[0], max((Int(n[1]) ?? 1) - 1, 0)) : (a, 0)
                }
                if typed.count == 2 {
                    @MainActor func field() -> (name: String, role: String, element: AnyObject)? {
                        let all = controls().filter { $0.role == "AXTextField" }
                        return names.lazy.compactMap { n in all.filter { $0.name == n.name }.dropFirst(n.nth).first }.first
                    }
                    // (the text box that is typed in: the field's own, once it is in a window)
                    @MainActor func box(_ e: AnyObject) -> NSTextField? {
                        guard let b = ((e as? NSCell)?.controlView ?? e) as? NSTextField, b.window != nil else { return nil }
                        return b
                    }
                    if var c = await awaited({ field() }) {
                        // (a field a command has only just filled its row with, as Dynamic DNS's are once the server has answered, is named a
                        // moment before its text box is in the window, a long moment on a slow Mac nobody sits at. Its accessibility value
                        // can be set then, but the app doesn't take that as typing and the button that waits for the text stays greyed out:
                        // the text box is waited for, the field looked for afresh each time)
                        var waited = 0.0
                        while box(c.element) == nil, waited < 15 {
                            try? await Task.sleep(nanoseconds: 250_000_000); waited += 0.25
                            if waited.truncatingRemainder(dividingBy: 3) == 0 { enhanced(false); enhanced(true); try? await Task.sleep(nanoseconds: 500_000_000) }
                            if let again = field() { c = again }
                        }
                        // (as typing does it: the field's window is the one typed in, the field takes the keyboard, what is in it is
                        // selected, the text goes in. A sheet that has just opened becomes the window typed in only at the end of its
                        // opening, and what was typed before that may not stay, as on a slow Mac nobody sits at: the field is read
                        // back after a moment, as a person looks at what they typed, and typed in again where it didn't stay)
                        var how = "into its accessibility value, as \(type(of: c.element)) had no text box in a window after \(Int(waited)) s"
                        if let field = box(c.element), let w = field.window {
                            for attempt in 1...3 {
                                if !NSApp.isActive || !w.isKeyWindow {
                                    NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil)
                                    for _ in 0..<25 where !(NSApp.isActive && w.isKeyWindow) { try? await Task.sleep(nanoseconds: 200_000_000) }
                                }
                                guard w.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else { how = "into a field that didn't take the keyboard"; break }
                                editor.selectAll(nil); editor.insertText(typed[1], replacementRange: editor.selectedRange())
                                try? await Task.sleep(nanoseconds: 800_000_000)
                                how = "typed \(attempt) time\(attempt == 1 ? "" : "s")\(w.isKeyWindow ? "" : ", its window not the one typed in")"
                                if field.stringValue == typed[1] { break }
                                how += ", it didn't stay"
                            }
                            if waited > 0 { how += String(format: ", its text box there after %.2f s", waited) }
                        } else { (c.element as? NSObject)?.setValue(typed[1], forKey: "accessibilityValue") }
                        fputs("TYPED\t\(name)\t\(typed[1])\t\(how)\n", stderr)
                    } else { fputs("NOFIELD\t\(name)\n", stderr) }
                    try? await Task.sleep(nanoseconds: 800_000_000); continue
                }
                @MainActor func look() async -> (name: String, role: String, element: AnyObject)? { await awaited { () -> (name: String, role: String, element: AnyObject)? in
                    // (one that is greyed out is waited for, as a person waits)
                    let all = controls().filter { $0.role != "AXTextField" && $0.element.responds(to: NSSelectorFromString("accessibilityPerformPress"))
                        && (!$0.element.responds(to: NSSelectorFromString("isAccessibilityEnabled")) || (($0.element as? NSObject)?.value(forKey: "accessibilityEnabled") as? Bool ?? true)) }
                    return names.lazy.compactMap { n in all.filter { $0.name == n.name }.dropFirst(n.nth).first ?? all.filter { $0.name.hasPrefix(n.name) }.dropFirst(n.nth).first }.first
                } }
                var found = await look()
                if let c = found, await reveal(c.element) { fputs("PRESSED\t\(name)\tscrolled to\n", stderr); found = await look() }
                if let c = found {
                    let how = ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_OPEN"] ?? "press"       // (show, click: a menu is opened that way from the start)
                    let menu = c.role == "AXMenuButton"
                    if menu { opened.menu = nil }
                    // (where the menu is the control's own, as AppKit's are, it is there without being opened)
                    if menu, how == "press" {
                        let view = (c.element as? NSView) ?? (c.element as? NSCell)?.controlView
                        if let own = (c.element as? NSPopUpButtonCell)?.menu ?? (view as? NSPopUpButton)?.menu ?? view?.menu, !items(own).isEmpty {
                            opened.menu = own; fputs("PRESSED\t\(name)\tits menu, as \(type(of: c.element)) has it\n", stderr)
                        }
                    }
                    @MainActor func there(_ seconds: Double) async -> Bool {
                        for _ in 0..<Int(seconds * 10) where opened.menu == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                        return opened.menu != nil
                    }
                    // (where a press has not opened a menu before, in this run, the next menu is asked for at once)
                    let pressed = !menu || (how == "press" && opened.menu == nil && pressOpens.yes)
                    if pressed { _ = c.element.perform(NSSelectorFromString("accessibilityPerformPress")); fputs("PRESSED\t\(name)\n", stderr) }
                    // (a menu that a press doesn't open, as some don't on macOS 26: asked for as a screen reader asks, then clicked where it is,
                    // with a click made here, so the Mac's own pointer stays where it was)
                    var c = c
                    if menu, !(await there(pressed ? 2.5 : 0)), !NSApp.isActive {
                        // (such a menu opens for the app in front: one that is behind, as the copy sometimes is on a Mac nobody sits at, is
                        // brought forward first, and the control is looked for again where it then is)
                        NSApp.activate(ignoringOtherApps: true)
                        NSApp.windows.first { $0.isVisible && $0.canBecomeKey && $0.sheetParent == nil && $0.attachedSheet == nil }?.makeKeyAndOrderFront(nil)
                        for _ in 0..<40 where !NSApp.isActive { try? await Task.sleep(nanoseconds: 200_000_000) }
                        fputs("PRESSED\t\(name)\tthe app brought to the front\(NSApp.isActive ? "" : ", which it didn't come to")\n", stderr)
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        if let fresh = await look() { c = fresh; if await reveal(fresh.element), let again = await look() { c = again } }
                    }
                    if menu, opened.menu == nil, how != "click", c.element.responds(to: NSSelectorFromString("accessibilityPerformShowMenu")) {
                        if pressed { pressOpens.yes = false }
                        // (a menu opened this way holds the app until it closes, and on a Mac nobody sits at nothing closes it: while it is held,
                        // it is told to close, with something for the loop it is held in to wake to)
                        let closing = Timer(timeInterval: 0.25, repeats: true) { _ in
                            MainActor.assumeIsolated {
                                guard let m = opened.menu else { return }
                                m.cancelTrackingWithoutAnimation()
                                if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                 windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(wake, atStart: true) }
                            }
                        }
                        RunLoop.main.add(closing, forMode: .common)
                        let began = Date()
                        _ = c.element.perform(NSSelectorFromString("accessibilityPerformShowMenu"))
                        closing.invalidate()
                        fputs("PRESSED\t\(name)\tasked for its menu, held \(String(format: "%.1f", Date().timeIntervalSince(began))) s\n", stderr)
                    }
                    // (and that as many as three times, the control looked for afresh each time and its window brought to the front: a list that
                    // has just been drawn again has moved it, and a window that isn't the front one takes the first click for itself)
                    if menu, !(await there(how == "click" ? 0 : 2.5)) {
                        var target = c
                        for attempt in 1...3 where opened.menu == nil {
                            if attempt > 1, let fresh = await look() { target = fresh; if await reveal(fresh.element), let again = await look() { target = again } }
                            guard target.element.responds(to: NSSelectorFromString("accessibilityFrame")),
                                  let frame = ((target.element as? NSObject)?.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue, frame.width > 0 else { break }
                            let at = NSPoint(x: frame.midX, y: frame.midY)
                            guard let w = NSApp.windows.filter({ $0.isVisible && $0.frame.contains(at) }).max(by: { $0.orderedIndex > $1.orderedIndex }) else { break }
                            let front = "\(NSApp.isActive ? "the app in front" : "the app behind"), \(w.isKeyWindow ? "its window the one typed in" : "its window not the one typed in")"
                            if !NSApp.isActive || !w.isKeyWindow {
                                NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil)
                                for _ in 0..<25 where !(NSApp.isActive && w.isKeyWindow) { try? await Task.sleep(nanoseconds: 200_000_000) }
                                try? await Task.sleep(nanoseconds: 400_000_000)
                            }
                            @MainActor func mouse(_ kind: NSEvent.EventType) -> NSEvent? {
                                NSEvent.mouseEvent(with: kind, location: w.convertPoint(fromScreen: at), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)
                            }
                            // (a menu opened by a click holds the app until it closes, and on a Mac nobody sits at it waits for a mouse: while
                            // the click is held, the menu is told to close, the button is let go and Esc is pressed, again and again)
                            let again = Timer(timeInterval: 0.3, repeats: true) { _ in
                                MainActor.assumeIsolated {
                                    opened.menu?.cancelTrackingWithoutAnimation()
                                    if let up = mouse(.leftMouseUp) { NSApp.postEvent(up, atStart: true) }
                                    if opened.menu != nil, let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                                                      context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) { NSApp.postEvent(esc, atStart: true) }
                                }
                            }
                            RunLoop.main.add(again, forMode: .common)
                            let began = Date()
                            if let down = mouse(.leftMouseDown), let up = mouse(.leftMouseUp) { NSApp.postEvent(up, atStart: false); w.sendEvent(down) }
                            again.invalidate()
                            let came = await there(3)
                            let screen = w.screen?.frame ?? .zero
                            fputs("PRESSED\t\(name)\tclick \(attempt) on a \(type(of: target.element)) at \(Int(at.x)),\(Int(at.y)) of a screen \(Int(screen.width))x\(Int(screen.height)), \(front), held \(String(format: "%.1f", Date().timeIntervalSince(began))) s: \(came ? "its menu opened" : "no menu")\n", stderr)
                        }
                    }
                } else {
                    // (one that is there but greyed out says so: what it waits for hasn't come)
                    let greyed = controls().contains { c in names.contains { c.name == $0.name } && c.element.responds(to: NSSelectorFromString("isAccessibilityEnabled"))
                        && (c.element as? NSObject)?.value(forKey: "accessibilityEnabled") as? Bool == false }
                    fputs("NOCONTROL\t\(name)\(greyed ? "\tthere, greyed out" : "")\n", stderr)
                }
                await settle()
            }
            opened.menu?.cancelTrackingWithoutAnimation()
            // (what the window shows of the commands it ran, to compare with what they printed)
            fputs("LOG\t" + m.log.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: "\\t") + "\n", stderr)
            fputs("DONE\n", stderr)
        case "menu":
            let path = (ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_MENU"] ?? "").components(separatedBy: ">")
            if let menu = NSApp.mainMenu?.items.first(where: { $0.title == path[0] })?.submenu {
                menu.update()
                fputs("MENU\t" + menu.items.map { $0.isSeparatorItem ? "-" : $0.title + ($0.isEnabled ? "" : " (off)") }.joined(separator: "\t") + "\n", stderr)
                if path.count > 1, let i = menu.items.firstIndex(where: { $0.title == path[1] }) { menu.performActionForItem(at: i); fputs("CHOSEN\t\(path[1])\n", stderr) }
                else if path.count > 1 { fputs("NOITEM\t\(path[1])\n", stderr) }
            } else { fputs("NOMENU\t" + (NSApp.mainMenu?.items.map(\.title).joined(separator: ", ") ?? "no menu bar") + "\n", stderr) }
        case "report": m.reportTarget = ReportTarget(server: m.server, device: ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_DEVICE"])
        case "limit":
            if let d = ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_DEVICE"] ?? m.devices.first?.name {
                m.limitTarget = LimitTarget(server: m.server, device: d)
            }
        default: break
        }
    }
}

/// The press steps for the app lock (see above); nil for a step that isn't one of them.
@MainActor
private func lockStep(_ step: String) async -> String? {
    @MainActor func event(_ id: Int, _ files: [String] = []) {
        let e = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(id),
                                       targetDescriptor: NSAppleEventDescriptor(processIdentifier: getpid()),
                                       returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if !files.isEmpty {
            let list = NSAppleEventDescriptor.list()
            for f in files { list.insert(NSAppleEventDescriptor(fileURL: URL(fileURLWithPath: f)), at: 0) }
            e.setParam(list, forKeyword: AEKeyword(keyDirectObject))
        }
        _ = try? e.sendEvent(options: [.noReply], timeout: 5)
    }
    switch step {
    case "lock": AppLock.shared.lock()
    case "sleep": NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
    case "switch": NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.sessionDidResignActiveNotification, object: NSWorkspace.shared)
    case "reopen": event(Int(kAEReopenApplication))
    case "minimise": NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible }?.miniaturize(nil)
    case "unminimise": NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isMiniaturized }?.deminiaturize(nil)
    case "openfile": event(Int(kAEOpenDocuments), [ProcessInfo.processInfo.environment["VPNSYNC_PREVIEW_FILE"] ?? "/etc/hosts"])
    case "look":
        // every window the app has (put away or not), everything a screen reader can be told from the app, and the menu bar's menus
        fputs("LOCKED\t\(AppLock.shared.locked)\n", stderr)
        fputs("WINDOWS\t" + NSApp.windows.map { w in
            "\(w.className) id=\(w.identifier?.rawValue ?? "") title=\(w.title) visible=\(w.isVisible) mini=\(w.isMiniaturized) dock=\(w.miniwindowImage === AppLock.dockPicture ? "lock" : "window") sheet=\(w.sheetParent != nil)"
        }.joined(separator: "\t") + "\n", stderr)
        @MainActor func said(_ e: AnyObject, _ what: String) -> String {
            guard e.responds(to: NSSelectorFromString(what)) else { return "" }
            let v = e.perform(NSSelectorFromString(what))?.takeUnretainedValue()
            return (v as? String) ?? (v as? NSAttributedString)?.string ?? ""
        }
        // (AXTEXT: from the app, as a screen reader reaches it; AXALL: from every window object the app has, put away or not)
        @MainActor func texts(from start: [AnyObject]) -> [String] {
        var texts: [String] = [], seen = Set<ObjectIdentifier>(), stack: [(AnyObject, Int)] = start.map { ($0, 0) }
        while let (e, depth) = stack.popLast(), texts.count < 20000 {
            guard seen.insert(ObjectIdentifier(e)).inserted else { continue }
            for what in ["accessibilityLabel", "accessibilityTitle", "accessibilityValue", "accessibilityHelp", "accessibilityPlaceholderValue"] {
                let t = said(e, what); if !t.isEmpty { texts.append(t.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")) }
            }
            guard depth < 80, e.responds(to: NSSelectorFromString("accessibilityChildren")),
                  let kids = e.perform(NSSelectorFromString("accessibilityChildren"))?.takeUnretainedValue() as? [AnyObject] else { continue }
            stack += kids.map { ($0, depth + 1) }
        }
        return texts
        }
        // (a screen reader is given the app's windows that are on screen, the menu bar's and the menus)
        fputs("AXTEXT\t" + texts(from: [NSApp] + NSApp.windows.filter { $0.isVisible } + ((NSApp.accessibilityWindows() as [Any]?) ?? []).map { $0 as AnyObject }).joined(separator: "\t") + "\n", stderr)
        fputs("AXALL\t" + texts(from: NSApp.windows).joined(separator: "\t") + "\n", stderr)
        for top in NSApp.mainMenu?.items ?? [] {
            guard let menu = top.submenu else { continue }
            menu.update()
            fputs("MENU\t\(top.title)\t" + menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map { $0.title + ($0.isEnabled ? "" : " (off)") }.joined(separator: "\t") + "\n", stderr)
        }
    default:
        if step.hasPrefix("wait:") { try? await Task.sleep(nanoseconds: UInt64((Double(step.dropFirst(5)) ?? 1) * 1e9)); return "" }
        guard step.hasPrefix("picture:"), let dir = ProcessInfo.processInfo.environment["VPNSYNC_PICTURES"] else { return nil }
        // what each window on screen shows, drawn by the app itself (no permission to record the screen is needed for it)
        var made: [String] = []
        for (i, w) in NSApp.windows.enumerated() where w.isVisible && !AppLock.menuBarItem(w) {
            guard let v = w.contentView?.superview ?? w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: rep)
            let name = "\(step.dropFirst(8))-\(i)-\(w.identifier?.rawValue.replacingOccurrences(of: "/", with: "_") ?? "window").png"
            if let png = rep.representation(using: .png, properties: [:]), (try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))) != nil { made.append(name) }
        }
        return "\t" + made.joined(separator: " ")
    }
    return ""
}

/// Test hook: with VPNSYNC_LOOK_ACTIVE set, every window draws as the active one (blue selection, coloured window
/// buttons) while the app is in the background, so screenshots can be taken without bringing it to the front.
@MainActor
func lookActiveIfRequested() {
    guard ProcessInfo.processInfo.environment["VPNSYNC_LOOK_ACTIVE"] != nil else { return }
    // (the underscored ones are what AppKit draws by; any this macOS doesn't have are passed over)
    let methods: [(cls: AnyClass, names: [String])] = [
        (NSWindow.self, ["isKeyWindow", "isMainWindow", "hasKeyAppearance", "isOnActiveSpace", "_isOnActiveScreen", "_hasActiveAppearance",
                         "_hasKeyAppearance", "_hasMainAppearance", "_hasActiveAppearanceIgnoringKeyFocus", "_hasActiveControls"]),
        (NSClassFromString("NSThemeFrame") ?? NSView.self, ["_currentThemeStateIsActive"]),
        (NSApplication.self, ["isActive", "_isActiveApp"])]
    for entry in methods {
        for name in entry.names {
            guard let m = class_getInstanceMethod(entry.cls, NSSelectorFromString(name)) else { continue }
            let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
            method_setImplementation(m, imp_implementationWithBlock(yes))
        }
    }
    // AppKit and SwiftUI also follow the notifications of a change of focus (another Space, another app): say
    // again, every second, that the app and its windows are the active ones
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
        MainActor.assumeIsolated {
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            for w in NSApp.windows where w.isVisible {
                // (what AppKit calls on a window that becomes key)
                if w.responds(to: NSSelectorFromString("acquireKeyAppearance")) { w.perform(NSSelectorFromString("acquireKeyAppearance")) }
                NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: w)
                NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: w)
            }
        }
    }
}

/// Test hook for the Update button (Updater.swift), for a run on this Mac against an HTTPS server of the test's own, with a key and a
/// certificate made for the test. Nothing of it is in a build without UI_TEST_HOOKS.
///   VPNSYNC_UPDATE_TEST_ADDRESS=https://127.0.0.1:PORT/download   the release's files are taken from <address>/v<version>/<name>
///   VPNSYNC_UPDATE_TEST_KEY=BASE64    the one key a SHA256SUMS is taken with, in place of SignedRelease.keys
///   VPNSYNC_UPDATE_TEST_CERT=HEX      the SHA-256 of the server's certificate: that certificate, and no other, is taken for it
///   VPNSYNC_UPDATE_TEST_LOG=PATH      where what the reopened app writes to stderr goes
/// The new app must have this one's own bundle id (a test copy has one of its own, so that it never shares the installed app's
/// settings), and the reopened app is given this one's HOME and VPNSYNC_ variables, so that it opens on the same demo home (not the
/// steps to press: it only says what it shows).
func updateTestSource() -> UpdateSource? {
    let env = ProcessInfo.processInfo.environment
    guard let address = env["VPNSYNC_UPDATE_TEST_ADDRESS"], let key = env["VPNSYNC_UPDATE_TEST_KEY"] else { return nil }
    var s = UpdateSource()
    s.address = address
    s.keys = [key]
    s.bundleID = Bundle.main.bundleIdentifier ?? s.bundleID
    s.certificate = env["VPNSYNC_UPDATE_TEST_CERT"]
    // (open hands the app its own environment too, the steps with it: they are emptied)
    for (k, v) in env.sorted(by: { $0.key < $1.key }) where k == "HOME" || k.hasPrefix("VPNSYNC_") {
        s.reopenOptions += ["--env", k == "VPNSYNC_PREVIEW_PRESS" ? "\(k)=" : "\(k)=\(v)"]
    }
    if let log = env["VPNSYNC_UPDATE_TEST_LOG"] { s.reopenOptions += ["--stderr", log] }
    return s
}

#else

@MainActor func lookActiveIfRequested() {}

@MainActor func openPanelPreviewIfRequested(_ m: Model) {}
@MainActor func openSheetPreviewIfRequested(_ m: Model) {}

#endif
