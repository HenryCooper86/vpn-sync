// Shared look, the same as the Mac app's and the website's demo: a dusk backdrop (indigo to violet; pale on Light),
// flat cards with a hairline edge, pills, purple main buttons, and the colours for online and download/upload.
import SwiftUI

enum Palette {
    static let online = Color(red: 0.11, green: 0.69, blue: 0.48)
    static let other = Color(red: 0.65, green: 0.55, blue: 0.98)
    static let download = Dusk.pair(Dusk.rgb(0x3D7CF2), Dusk.rgb(0x4A86F5))
    static let upload = Dusk.pair(Dusk.rgb(0xE57B2A), Dusk.rgb(0xEE8A3C))
    /// Trends (the Mac's colour for traffic per day).
    static let daily = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.565, green: 0.522, blue: 0.914, alpha: 1)
                                                                      : UIColor(red: 0.384, green: 0.314, blue: 0.839, alpha: 1) })
}

/// The look's own colours, each with its Light and Dark value.
enum Dusk {
    static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
    static func pair(_ light: UIColor, _ dark: UIColor) -> Color { Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light }) }

    /// Main buttons (white text on it, on both backdrops).
    static let accent = Color(rgb(0x5B4EE0))
    static let danger = Color(rgb(0xE5484D))
    /// The accent as text or an icon (the Mac's brandInk).
    static let onInk = pair(rgb(0x0B6B4A), rgb(0x4FD6A2))          // "on", as text
    static let ink = pair(rgb(0x5B4EE0), rgb(0xB3AAFF))
    /// The backdrop, from the top left to the bottom right, and the soft light in its top left corner.
    static let top = pair(rgb(0xEFEDFB), rgb(0x2C245F))
    static let mid = pair(rgb(0xF4F3FB), rgb(0x1D1A44))
    static let bottom = pair(rgb(0xEAEEFA), rgb(0x142142))
    static let glow = pair(rgb(0x606EFF, 0.16), rgb(0x606EFF, 0.28))
    /// A card, its edge, a pill, a hairline; the ring around an avatar's dot (the backdrop's colour).
    static let panel = pair(UIColor.white.withAlphaComponent(0.74), UIColor.white.withAlphaComponent(0.07))
    static let rim = pair(rgb(0xDCD9EC), UIColor.white.withAlphaComponent(0.13))
    static let pill = pair(UIColor.white.withAlphaComponent(0.92), UIColor.white.withAlphaComponent(0.10))
    /// A set-back area on a card: an icon's tile, a switch that belongs to another.
    static let track = pair(rgb(0x16142D, 0.06), UIColor.white.withAlphaComponent(0.09))
    static let ring = pair(rgb(0xF4F3FB), rgb(0x211C4C))
    /// Solid, for what floats over the content.
    static let raised = pair(.white, rgb(0x2E295C))
}

/// What sits behind every screen.
struct Backdrop: View {
    var body: some View {
        ZStack {
            LinearGradient(stops: [.init(color: Dusk.top, location: 0), .init(color: Dusk.mid, location: 0.55), .init(color: Dusk.bottom, location: 1)],
                           startPoint: UnitPoint(x: 0.2, y: 0), endPoint: UnitPoint(x: 0.8, y: 1))
            EllipticalGradient(colors: [Dusk.glow, Dusk.glow.opacity(0)], center: UnitPoint(x: 0.1, y: 0),
                               startRadiusFraction: 0, endRadiusFraction: 0.7)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// A card: a faint fill and a hairline edge.
    func card(_ radius: CGFloat = 22, padding: CGFloat = 16) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Dusk.panel))
            .overlay(shape.strokeBorder(Dusk.rim, lineWidth: 1))
    }

    /// A message floating over the content (progress, toasts): solid, so the cards scrolling under it don't show
    /// through its text.
    func banner(_ radius: CGFloat = 18) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self.padding(.horizontal, 16).padding(.vertical, 12)
            .background(shape.fill(Dusk.raised))
            .overlay(shape.strokeBorder(Dusk.rim, lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
    }

    /// A small capsule (status pills, badges).
    func pill(_ tint: Color? = nil) -> some View {
        self.padding(.horizontal, 11).padding(.vertical, 6)
            .background(Capsule().fill(tint.map { $0.opacity(0.18) } ?? Dusk.pill))
            .overlay(Capsule().strokeBorder(tint.map { $0.opacity(0.45) } ?? Dusk.rim, lineWidth: 1))
    }

    /// A form or list in a sheet: the backdrop behind it, in place of the system's grey.
    func duskList() -> some View {
        self.scrollContentBackground(.hidden).background(Backdrop())
    }
}

/// The main action on a screen: a purple capsule (red for one that stops or removes).
struct MainButtonStyle: ButtonStyle {
    var danger = false
    func makeBody(configuration: Configuration) -> some View { MainButtonBody(configuration: configuration, danger: danger) }
}

private struct MainButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let danger: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size
    var body: some View {
        let fill = danger ? Dusk.danger : Dusk.accent
        configuration.label
            .font((size == .small || size == .mini ? Font.subheadline : size == .large ? Font.headline : Font.body).weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, size == .small || size == .mini ? 12 : size == .large ? 22 : 16)
            .padding(.vertical, size == .small || size == .mini ? 6 : size == .large ? 13 : 9)
            .background(Capsule().fill(fill).shadow(color: fill.opacity(enabled ? 0.45 : 0), radius: 7, y: 3))
            .opacity(configuration.isPressed ? 0.8 : enabled ? 1 : 0.45)
            .contentShape(Capsule())
    }
}

/// A coloured dot, glowing when on.
struct StatusDot: View {
    let color: Color
    var on = true
    var size: CGFloat = 8
    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
            .shadow(color: on ? color.opacity(0.8) : .clear, radius: 3)
    }
}

/// The device's icon on a colour picked from its name, with an online dot.
struct DeviceAvatar: View {
    let kind: DeviceKind
    let online: Bool
    var size: CGFloat = 40
    var name: String = ""
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let h = Double(name.utf8.reduce(UInt64(5381)) { ($0 << 5) &+ $0 &+ UInt64($1) } % 1000) / 1000
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: kind.symbol)
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(LinearGradient(colors: [Color(hue: h, saturation: 0.56, brightness: scheme == .dark ? 0.68 : 0.74), Color(hue: h, saturation: 0.60, brightness: scheme == .dark ? 0.56 : 0.62)],
                                                         startPoint: .top, endPoint: .bottom)))
                .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1))
                .saturation(online ? 1 : 0.45).opacity(online ? 1 : 0.75)
            Circle()
                .fill(online ? Palette.online : Color(red: 0x8A / 255.0, green: 0x87 / 255.0, blue: 0xA8 / 255.0))
                .frame(width: size * 0.3, height: size * 0.3)
                .overlay(Circle().stroke(Dusk.ring, lineWidth: 2.5))
        }
        .accessibilityLabel(online ? String(localized: "Online") : String(localized: "Offline"))
    }
}

/// "Paused" capsule.
struct PausedBadge: View {
    let info: PauseInfo
    var body: some View {
        Label(info.reason == "expired" ? "Expired" : info.reason == "hours" ? "Off hours" : "Paused", systemImage: info.reason == "hours" ? "clock" : "pause.fill")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Color.orange.opacity(0.16), in: Capsule())
            .accessibilityHint(info.label)
    }
}

/// A small capsule meter: download blue below the warning level, orange from it, red at 100%.
struct UsageMeter: View {
    let fraction: Double
    var width: CGFloat = 60
    var body: some View {
        let f = max(0, min(1, fraction))
        let color: Color = fraction >= 1 ? .red : fraction >= (usageWarnFraction ?? 1) ? .orange : Palette.download
        ZStack(alignment: .leading) {
            Capsule().fill(.primary.opacity(0.12))
            Capsule().fill(color).frame(width: max(f > 0 ? 4 : 0, width * f))
        }
        .frame(width: width, height: 5)
        .accessibilityElement()
        .accessibilityLabel("Usage")
        .accessibilityValue(String(localized: "\(Int(fraction * 100)) percent of the limit"))
    }
}

/// Down above the line, up below it, last 15 minutes.
import Charts
struct Sparkline: View {
    let points: [TrafficPoint]
    var height: CGFloat = 26
    var body: some View {
        let top = max(points.map { max($0.down, $0.up) }.max() ?? 1, 1)
        Chart {
            ForEach(points) { p in
                AreaMark(x: .value("t", p.time), y: .value("v", p.down), series: .value("d", "Download"), stacking: .unstacked)
                    .foregroundStyle(Palette.download.opacity(0.25)).interpolationMethod(.monotone)
                LineMark(x: .value("t", p.time), y: .value("v", p.down), series: .value("d", "Download"))
                    .foregroundStyle(Palette.download).lineStyle(StrokeStyle(lineWidth: 1.5)).interpolationMethod(.monotone)
                AreaMark(x: .value("t", p.time), y: .value("v", -p.up), series: .value("d", "Upload"), stacking: .unstacked)
                    .foregroundStyle(Palette.upload.opacity(0.25)).interpolationMethod(.monotone)
                LineMark(x: .value("t", p.time), y: .value("v", -p.up), series: .value("d", "Upload"))
                    .foregroundStyle(Palette.upload).lineStyle(StrokeStyle(lineWidth: 1.5)).interpolationMethod(.monotone)
            }
            RuleMark(y: .value("z", 0)).foregroundStyle(.secondary.opacity(0.25)).lineStyle(StrokeStyle(lineWidth: 0.5))
        }
        .chartYScale(domain: -top...top)
        .chartXAxis(.hidden).chartYAxis(.hidden)
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

func relative(_ d: Date) -> String { d.formatted(.relative(presentation: .named)) }
