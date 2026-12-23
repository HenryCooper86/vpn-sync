// Visual system: the dusk look of the website's demo (indigo to violet, purple main buttons, pills, flat rows
// with hairlines) and its pale counterpart for Light, the backdrop, panels, pills and buttons, the signal orb,
// avatars. The accent is VPN Sync's own purple, whatever macOS is set to.
import SwiftUI
import AppKit

// MARK: - Themes

struct Theme: Identifiable, Equatable {
    let id: String
    let dark: Bool
    let top: Color        // backdrop, from the top left corner…
    let mid: Color
    let bottom: Color     // …to the bottom right
    let glow: Color       // soft light in the top left corner
    let online: Color     // "connected" (signal green)
    let accent: Color     // main buttons
    let accentInk: Color  // the accent as text, icons and thin strokes
    let line: Color       // hairlines
    let panel: Color      // a card on the backdrop
    let rim: Color        // its edge, and a pill's
    let pill: Color       // ordinary buttons and capsules
    let track: Color      // behind a row of tabs
    let chosen: Color     // the chosen tab
    let chosenInk: Color  // its text
    let well: Color       // set-back areas: the Activity column, command output
    let ring: Color       // around an avatar's status dot (the backdrop's colour there)

    static let light = Theme(id: "light", dark: false,
        top: Color(hex: 0xEFEDFB), mid: Color(hex: 0xF4F3FB), bottom: Color(hex: 0xEAEEFA),
        glow: Color(hex: 0x606EFF, alpha: 0.16), online: Color(hex: 0x16A06E),
        accent: Color(hex: 0x5B4EE0), accentInk: Color(hex: 0x5B4EE0),
        line: Color(hex: 0xDCD9EC), panel: Color.white.opacity(0.74), rim: Color(hex: 0xDCD9EC),
        pill: Color.white.opacity(0.92), track: Color(hex: 0x16142D, alpha: 0.07),
        chosen: .white, chosenInk: Color(hex: 0x16142D),
        well: Color(hex: 0x16142D, alpha: 0.035), ring: Color(hex: 0xF4F3FB))
    static let dark = Theme(id: "dark", dark: true,
        top: Color(hex: 0x2C245F), mid: Color(hex: 0x1D1A44), bottom: Color(hex: 0x142142),
        glow: Color(hex: 0x606EFF, alpha: 0.28), online: Color(hex: 0x1BAF7A),
        accent: Color(hex: 0x5B4EE0), accentInk: Color(hex: 0xB3AAFF),
        line: Color.white.opacity(0.08), panel: Color.white.opacity(0.07), rim: Color.white.opacity(0.13),
        pill: Color.white.opacity(0.10), track: Color.white.opacity(0.08),
        chosen: Color.white.opacity(0.94), chosenInk: Color(hex: 0x231D4F),
        well: Color.black.opacity(0.14), ring: Color(hex: 0x211C4C))
}

extension Color {
    /// The accent as text or an icon: the purple on Light, a paler one on Dark (by the app's appearance).
    static let brandInk = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 0xB3 / 255.0, green: 0xAA / 255.0, blue: 1, alpha: 1)
                                                         : NSColor(srgbRed: 0x5B / 255.0, green: 0x4E / 255.0, blue: 0xE0 / 255.0, alpha: 1)
    })
}

/// Appearance choice: follow macOS, or force light or dark.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case auto, light, dark
    var id: String { rawValue }
    var label: String { self == .auto ? String(localized: "Automatic") : self == .light ? String(localized: "Light") : String(localized: "Dark") }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

private struct ThemeKey: EnvironmentKey { static let defaultValue = Theme.dark }
extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

/// Applies the appearance app-wide (so sheets, Settings and the menu bar panel match) and puts
/// the matching palette and backdrop behind the content.
struct Themed<Content: View>: View {
    @AppStorage("appearance") private var mode = AppearanceMode.auto.rawValue
    @Environment(\.colorScheme) private var scheme
    var backdrop = true
    @ViewBuilder let content: Content

    var body: some View {
        let t = resolved
        content
            .scrollIndicators(.never)     // everything still scrolls; the bars are only drawn over the content
            .background { if backdrop { Backdrop().ignoresSafeArea() } }
            .tint(t.accent)               // switches, checkboxes, links and progress bars: the purple, not the macOS accent
            .environment(\.theme, t)      // outermost, so the backdrop sees it too
            .onAppear { apply() }
            .onChange(of: mode) { apply() }
    }

    private var resolved: Theme {
        switch AppearanceMode(rawValue: mode) ?? .auto {
        case .light: return .light
        case .dark: return .dark
        case .auto: return scheme == .dark ? .dark : .light
        }
    }

    private func apply() {
        switch AppearanceMode(rawValue: mode) ?? .auto {
        case .auto: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

// MARK: - Backdrop

/// What sits behind everything: the dusk gradient with a soft light in its top left corner (Light: the same in
/// pale), over a blur of whatever is behind the window, of which only a hint comes through.
struct Backdrop: View {
    @Environment(\.theme) private var t
    var body: some View {
        ZStack {
            WindowBlur()
            ZStack {
                LinearGradient(stops: [.init(color: t.top, location: 0), .init(color: t.mid, location: 0.55), .init(color: t.bottom, location: 1)],
                               startPoint: UnitPoint(x: 0.2, y: 0), endPoint: UnitPoint(x: 0.8, y: 1))
                EllipticalGradient(colors: [t.glow, t.glow.opacity(0)], center: UnitPoint(x: 0.1, y: 0),
                                   startRadiusFraction: 0, endRadiusFraction: 0.7)
            }
            .opacity(t.dark ? 0.95 : 0.93)
        }
    }
}

/// NSVisualEffectView blending with what's behind the window; follows light/dark by itself.
/// It also makes its window non-opaque, so nothing solid sits behind the blur.
struct WindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = SeeThroughBlur()
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

final class SeeThroughBlur: NSVisualEffectView {
    /// The lightest blurs macOS offers: HUD in dark mode, popover in light mode.
    private func pickMaterial() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        material = dark ? .hudWindow : .popover
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        pickMaterial()
    }
    override func viewDidMoveToWindow() {
        pickMaterial()
        super.viewDidMoveToWindow()
        guard let w = window, !(w is NSPanel) else { return }
        w.isOpaque = false
        w.backgroundColor = .clear
    }
}

// MARK: - Panels, pills and buttons
// (The helpers keep their names from when these were glass: they're used all over the app.)

private struct PanelStyle<S: InsettableShape>: ViewModifier {
    @Environment(\.theme) private var t
    let shape: S
    let tint: Color?
    let pill: Bool
    func body(content: Content) -> some View {
        content
            .background(shape.fill(tint.map { $0.opacity(t.dark ? 0.16 : 0.10) } ?? (pill ? t.pill : t.panel)))
            .overlay(shape.strokeBorder(tint.map { $0.opacity(t.dark ? 0.5 : 0.4) } ?? t.rim, lineWidth: 1))
    }
}

extension View {
    /// A card on the backdrop: a faint fill and a hairline edge; a tint makes it a notice (orange, red, green).
    func glassPanel(_ radius: CGFloat = 20, tint: Color? = nil) -> some View {
        modifier(PanelStyle(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), tint: tint, pill: false))
    }

    func glassCapsule(tint: Color? = nil) -> some View {
        modifier(PanelStyle(shape: Capsule(), tint: tint, pill: true))
    }

    /// Pill buttons. Only prominent ones are purple (red for one that removes), so the colour marks the one or two
    /// main actions on screen.
    func glassButton(prominent: Bool = false, danger: Bool = false) -> some View {
        buttonStyle(PillButtonStyle(prominent: prominent, danger: danger))
    }

    /// A drop-down menu whose chosen item can be read: macOS writes it in the tint, and the app's purple is too dark
    /// for text on Dark. For every Picker that is a menu; not for switches or segments, which the tint fills.
    func menuInk() -> some View { tint(.brandInk) }
    /// The same for a borderless button that is only an icon.
    func iconInk() -> some View { tint(.brandInk) }

    /// A menu that shows its whole custom label (macOS otherwise reduces it to plain text).
    func fullLabelMenu() -> some View {
        self.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    /// A menu that looks like a pill button (a menu doesn't take the buttons' own style).
    func pillMenu() -> some View {
        self.fullLabelMenu()
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 12).frame(height: 28)
            .glassCapsule()
    }
}

/// Buttons in the window, sheets and Settings: a pill, purple with a soft shadow when it's the main action.
struct PillButtonStyle: ButtonStyle {
    var prominent = false
    var danger = false
    func makeBody(configuration: Configuration) -> some View {
        PillButtonBody(configuration: configuration, prominent: prominent, danger: danger)
    }
}

private struct PillButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let prominent: Bool
    let danger: Bool
    @Environment(\.theme) private var t
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size
    @State private var hovering = false

    var body: some View {
        let small = size == .small || size == .mini
        let fill = danger ? Color(hex: 0xE5484D) : t.accent
        configuration.label
            .font(.system(size: small ? 11.5 : 13, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(prominent ? Color.white : configuration.role == .destructive || danger ? Color.red : Color.primary)
            .padding(.horizontal, small ? 10 : 14)
            .frame(minHeight: small ? 22 : 28)
            .background {
                if prominent { Capsule().fill(fill).shadow(color: fill.opacity(enabled ? 0.45 : 0), radius: 7, y: 3) }
                else { Capsule().fill(t.pill).overlay(Capsule().strokeBorder(t.rim, lineWidth: 1)) }
            }
            .brightness(configuration.isPressed ? -0.07 : hovering && enabled ? (t.dark || prominent ? 0.07 : -0.03) : 0)
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Capsule())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Resume, on a paused device's row: the signal green (it's the way back to "connected").
struct ResumeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 10).frame(minHeight: 22)
            .background(Color(hex: 0x1BAF7A), in: Capsule())
            .brightness(configuration.isPressed ? -0.07 : 0)
            .contentShape(Capsule())
    }
}

/// A row of pills of which one is chosen: the servers in the title bar, the window's tabs.
struct PillTabs<ID: Hashable>: View {
    @Environment(\.theme) private var t
    let items: [(id: ID, title: String)]
    @Binding var selection: ID
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.id) { item in
                let on = item.id == selection
                Button { selection = item.id } label: {
                    Text(verbatim: item.title)
                        .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        .foregroundStyle(on ? t.chosenInk : Color.primary.opacity(0.78))
                        .padding(.horizontal, 13).frame(height: 26)
                        .background {
                            if on { Capsule().fill(t.chosen).shadow(color: .black.opacity(t.dark ? 0 : 0.12), radius: 4, y: 1) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(t.track, in: Capsule())
    }
}

extension View {
    /// Sheet chrome: the backdrop behind it and pill buttons (main actions opt in to the purple with
    /// glassButton(prominent: true)).
    func glassSheet() -> some View {
        self.buttonStyle(PillButtonStyle())
            .scrollIndicators(.never)
            .background { Backdrop().ignoresSafeArea() }
    }

    /// Without scroll bars: the edge of a list that goes on fades out, so it's clear there is more (macOS 15+).
    @ViewBuilder func scrollFade(_ height: CGFloat = 28) -> some View {
        if #available(macOS 15.0, *) { modifier(ScrollFade(height: height)) } else { self }
    }
}

@available(macOS 15.0, *)
private struct ScrollFade: ViewModifier {
    let height: CGFloat
    @State private var above = false
    @State private var below = false

    private struct Edges: Equatable { var above: Bool, below: Bool }

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Edges.self) { g in
                Edges(above: g.visibleRect.minY > 2, below: g.contentSize.height - g.visibleRect.maxY > 2)
            } action: { _, e in
                above = e.above; below = e.below
            }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(above ? 0 : 1), .black], startPoint: .top, endPoint: .bottom).frame(height: height)
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(below ? 0 : 1)], startPoint: .top, endPoint: .bottom).frame(height: height)
                }
                .animation(.easeOut(duration: 0.15), value: above)
                .animation(.easeOut(duration: 0.15), value: below)
            }
    }
}

/// A hairline in the theme's colour.
struct Hairline: View {
    @Environment(\.theme) private var t
    var vertical = false
    var body: some View {
        if vertical { t.line.frame(width: 1) } else { t.line.frame(height: 1) }
    }
}

// MARK: - Signal orb

/// The header's centrepiece: a lit glass disc with the server's online count. It ripples once
/// when a device connects (not with Reduce Motion).
struct SignalOrb: View {
    @Environment(\.theme) private var t
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let count: Int?
    let live: Bool
    var size: CGFloat = 78
    @State private var ripple = 0

    var body: some View {
        ZStack {
            if ripple > 0 { RippleRing(color: t.online).id(ripple) }
            // a lit dusk disc, on Light too (the count is always white on it)
            Circle()
                .fill(RadialGradient(colors: [Color(hex: 0x5665C4), Color(hex: 0x1C2350)], center: UnitPoint(x: 0.3, y: 0.25),
                                     startRadius: 0, endRadius: size * 0.75))
                .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 1))
                .shadow(color: Color(hex: 0x5B6EFF, alpha: live ? 0.45 : 0.12), radius: size * 0.2)
                .saturation(live ? 1 : 0.55)
            VStack(spacing: -3) {
                Text(count.map(String.init) ?? "–")
                    .font(.system(size: size * 0.385, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                if size >= 60 {
                    Text("online").font(.system(size: 11, weight: .medium, design: .rounded)).opacity(0.75)
                }
            }
            .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .animation(.snappy, value: count)
        .onChange(of: count) { old, new in
            if let o = old, let n = new, n > o, !reduceMotion { ripple += 1 }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count.map { String(localized: "\($0) devices online") } ?? String(localized: "Live monitoring off"))
    }
}

private struct RippleRing: View {
    let color: Color
    @State private var go = false
    var body: some View {
        Circle()
            .stroke(color, lineWidth: 2)
            .scaleEffect(go ? 1.7 : 1)
            .opacity(go ? 0 : 0.9)
            .onAppear { withAnimation(.easeOut(duration: 1.2)) { go = true } }
    }
}

// MARK: - Device avatar

/// Initials on a colour picked from the device name, within the theme's hue range.
struct DeviceAvatar: View {
    @Environment(\.theme) private var t
    let name: String
    let online: Bool?
    var size: CGFloat = 34
    var kind: DeviceKind = .unknown

    var body: some View {
        let h = Double(stableHash(name) % 1000) / 1000
        // (the demo's hsl(h 42% 44%), a little lighter at the top)
        let top = Color(hue: h, saturation: 0.56, brightness: t.dark ? 0.68 : 0.74)
        let bottom = Color(hue: h, saturation: 0.60, brightness: t.dark ? 0.56 : 0.62)
        ZStack {
            Circle().fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
            Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1)
            if kind == .unknown {
                Text(initials(name))
                    .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            } else {
                LucideIcon(kind.icon, size: size * 0.5).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            if let online {
                Circle()
                    .fill(online ? t.online : Color(hex: 0x8A87A8))
                    .frame(width: size * 0.32, height: size * 0.32)
                    .overlay(Circle().stroke(t.ring, lineWidth: 2.5))
                    .offset(x: 2, y: 2)
            }
        }
        .accessibilityHidden(true)
    }

    /// "m1-20261123" → M1, "anna3" → A3, "home-iphone" → HI, "laptop" → La
    private func initials(_ s: String) -> String {
        let first = s.prefix(1).uppercased()
        let token = s.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? s
        if let d = token.firstIndex(where: \.isNumber) {
            return first + token[d...].prefix(while: \.isNumber).prefix(2)
        }
        let parts = s.split(whereSeparator: { $0 == "-" || $0 == "_" })
        if parts.count > 1, let c = parts[1].first { return first + String(c).uppercased() }
        return first + s.dropFirst().prefix(1).lowercased()
    }

    private func stableHash(_ s: String) -> UInt64 {
        s.utf8.reduce(5381) { ($0 << 5) &+ $0 &+ UInt64($1) }
    }
}

/// Icon and title close together (for small numeric labels like transfer speeds).
struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) { configuration.icon.imageScale(.small); configuration.title }
    }
}

// MARK: - Appearance picker

struct ThemePicker: View {
    @AppStorage("appearance") private var mode = AppearanceMode.auto.rawValue
    var body: some View {
        HStack(spacing: 16) {
            ForEach(AppearanceMode.allCases) { a in
                Button { mode = a.rawValue } label: { AppearanceSwatch(mode: a, selected: a.rawValue == mode) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(a.label) appearance")
                    .accessibilityAddTraits(a.rawValue == mode ? .isSelected : [])
            }
        }
    }
}

private struct AppearanceSwatch: View {
    let mode: AppearanceMode
    let selected: Bool
    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                switch mode {
                case .light: mini(.light)
                case .dark: mini(.dark)
                case .auto:
                    HStack(spacing: 0) {
                        mini(.light)
                        mini(.dark)
                    }
                }
            }
            .frame(width: 120, height: 78)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? Color.brandInk : Color.primary.opacity(0.15), lineWidth: selected ? 3 : 1))
            Text(mode.label).font(.callout.weight(selected ? .semibold : .regular))
        }
    }

    private func mini(_ t: Theme) -> some View {
        ZStack(alignment: .topLeading) {
            Backdrop().environment(\.theme, t)
            VStack(alignment: .leading, spacing: 5) {
                Capsule().fill(t.dark ? Color.white.opacity(0.9) : Color(hex: 0x16142D, alpha: 0.75)).frame(width: 40, height: 8)
                HStack(spacing: 4) {
                    Circle().fill(t.online).frame(width: 7, height: 7)
                    Capsule().fill(t.dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10)).frame(width: 30, height: 6)
                }
                Capsule().fill(t.accent).frame(width: 26, height: 8)
            }
            .padding(10)
        }
    }
}
