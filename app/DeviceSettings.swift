// What a device can have besides a limit and a last day: a label, a speed cap, internet hours and how many places
// at once (vpn-usage label / cap / hours / places on the server), new keys, and China-direct profiles.
import SwiftUI
import AppKit

/// A sheet about one device, or about a server's people.
struct DeviceSheetTarget: Identifiable, Equatable {
    enum Kind: String { case label, person, cap, hours, places, setupLink, auto, split, sites, two, tv, people }
    let kind: Kind
    let server: String
    var device = ""
    var id: String { "\(kind.rawValue)/\(server)/\(device)" }
}

struct DeviceSheet: View {
    let target: DeviceSheetTarget
    var body: some View {
        switch target.kind {
        case .label: LabelSheet(server: target.server, device: target.device)
        case .person: PersonSheet(server: target.server, device: target.device)
        case .cap: SpeedCapSheet(server: target.server, device: target.device)
        case .hours: HoursSheet(server: target.server, device: target.device)
        case .places: PlacesSheet(server: target.server, device: target.device)
        case .setupLink: SetupLinkSheet(server: target.server, device: target.device)
        case .auto: AutoConnectSheet(server: target.server, device: target.device)
        case .split: SplitSheet(server: target.server, device: target.device)
        case .sites: SitesSheet(server: target.server, device: target.device)
        case .two: TwoServersSheet(server: target.server, device: target.device)
        case .tv: SendToTVSheet(server: target.server, device: target.device)
        case .people: PeopleSheet(server: target.server)
        }
    }
}

extension Model {
    func open(_ kind: DeviceSheetTarget.Kind, _ device: String = "") {
        guard !server.isEmpty else { return }
        deviceSheet = DeviceSheetTarget(kind: kind, server: server, device: device)
    }

    /// The name shown for a device, if it has one.
    func deviceLabel(_ device: String, server s: String? = nil) -> String? { usageByServer[s ?? server]?.labels[device] }
    /// The label, else the name.
    func deviceTitle(_ device: String, server s: String? = nil) -> String { deviceLabel(device, server: s) ?? device }
    /// "Living room (tv)", or just the name.
    func fullTitle(_ device: String) -> String { fullTitle(device, server: server) }
    func fullTitle(_ device: String, server s: String) -> String { deviceLabel(device, server: s).map { "\($0) (\(device))" } ?? device }

    /// Why a command failed, for people: older server tools, or its own last line.
    func toolError(_ s: String, _ out: String) -> String {
        if out.contains("server install") || out.contains("tools are too old") {
            return String(localized: "\(s)'s server tools are older than this. Run Set Up for \(s) once (it keeps everything), then try again.")
        }
        if lastLines(out, 1).hasPrefix("vpn-sync: usage: ") { return Self.oldCLI }
        var why = lastLines(out, 1)
        // these end with what wasn't done (and rekey with a sync after that); the server said why
        if ["not everything was updated", "no new keys", "no second SSH port"].contains(where: { why.hasPrefix("vpn-sync: " + $0) }) {
            let said = out.components(separatedBy: "\n== ")[0].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .last { $0.hasPrefix("server: ") }
            why = said ?? why
        } else if why.hasPrefix("vpn-sync: no backup was made") {
            why = lastLines(out, 2).components(separatedBy: "\n")[0]
            if why.hasPrefix("== ") { why = "no backup was made" }
        }
        return why.replacingOccurrences(of: #"^((server|vpn-[a-z-]+|!): ?|! )+"#, with: "", options: .regularExpression)
    }

    static let oldCLI = String(localized: "The vpn-sync command on this Mac is older than this app. Run install-mac.sh again.")

    /// Whether the vpn-sync command here has a newer word. An older one takes "update" for a server's
    /// name, and would sync instead.
    func cliKnows(_ word: String) -> Bool {
        guard Self.newWords.contains(word) else { return true }
        let date = (try? FileManager.default.attributesOfItem(atPath: cliURL.path))?[.modificationDate] as? Date
        if let c = Self.cliWords, c.date == date { return c.all || c.words.contains(word) }
        var words: Set<String> = [], all = true      // not a script we can read: it answers for itself
        if let h = try? FileHandle(forReadingFrom: cliURL), let d = try? h.read(upToCount: 400_000), d.prefix(2) == Data("#!".utf8),
           let line = String(decoding: d, as: UTF8.self).split(separator: "\n").first(where: { $0.hasPrefix("COMMANDS=") }) {
            all = false
            words = Set(line.split(whereSeparator: { " \"=".contains($0) }).map(String.init))
        }
        Self.cliWords = (date, words, all)
        return all || words.contains(word)
    }
    private static let newWords: Set<String> = ["update", "ssh-port", "rekey", "label", "person", "cap", "hours", "places", "networks", "split", "doctor", "history", "backups", "ddns", "ipv6", "cloud", "to-tv"]
    private static var cliWords: (date: Date?, words: Set<String>, all: Bool)?

    /// Runs a command that changes a device's settings and reads the report again. Why it failed, or nil.
    func deviceChange(_ args: [String], server s: String, label: String) async -> String? {
        let (code, out) = await cli(args, label: label)
        await refreshUsage(s)
        return code == 0 ? nil : toolError(s, out)
    }

    /// New keys for a device on every VPN; then shows its new QR code, like after adding one.
    func rekey(_ name: String, on s: String) async {
        #if VPNSYNC_TUNNEL
        let (code, out) = await cuttingOff(s, [name], removes: false) { await cli(["rekey", s, name], label: String(localized: "Replacing \(name)'s keys…")) }
        #else
        let (code, out) = await cli(["rekey", s, name], label: String(localized: "Replacing \(name)'s keys…"))
        #endif
        guard code == 0 else {
            if code != -2 { setFailed(code, ([String(localized: "Replace Keys failed: \(toolError(s, out))")] + TwoServers.also(out, s)).joined(separator: "\n")) }
            await reloadAsync()
            return
        }
        await refreshUsage(s)
        guard s == server else { return }
        await reloadAsync()
        notices = [String(localized: "\(name) has new keys. Give it its new profile: the old one doesn't work any more.")] + TwoServers.also(out, s)
        qrDevice = devices.first { $0.name == name && $0.hasQR }
    }
}

/// A device's label with its name smaller next to it, or just its name.
struct DeviceTitle: View {
    let name: String
    let label: String?
    var size: CGFloat = 13
    var weight: Font.Weight = .semibold
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(verbatim: label ?? name).font(.system(size: size, weight: weight, design: .rounded)).lineLimit(1)
            if label != nil {
                Text(verbatim: name).font(.system(size: max(size * 0.8, 10), design: .rounded)).foregroundStyle(.secondary).lineLimit(1)
                    .layoutPriority(-1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A device's person, speed cap, internet hours and limit of places at once, under its name.
struct RulesLine: View {
    @EnvironmentObject var m: Model
    let name: String
    @AppStorage("groupByPerson") private var grouped = false
    static func shown(_ name: String, _ u: UsageState?, grouped: Bool) -> Bool {
        (!grouped && u?.person[name] != nil) || u?.caps[name] != nil || u?.hours[name] != nil || u?.places[name] != nil
    }
    var body: some View {
        let u = m.usage
        let person = grouped ? nil : u?.person[name], cap = u?.caps[name], hours = u?.hours[name], places = u?.places[name]
        if person != nil || cap != nil || hours != nil || places != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { items(person, cap, hours, places) }
                VStack(alignment: .leading, spacing: 3) { items(person, cap, hours, places) }
            }
        }
    }
    @ViewBuilder private func items(_ person: String?, _ cap: SpeedCap?, _ hours: InternetHours?, _ places: PlacesLimit?) -> some View {
        if let person { item("user", person) }
        if let cap { item("gauge", cap.summary).help("Speed cap on OpenVPN and WireGuard") }
        if let hours { item("clock", hours.summary).help("When it has internet: \(hours.summary)") }
        if let places { item("globe", places.summary).help("Places at once") }
    }
    private func item(_ icon: String, _ text: String) -> some View {
        Label(text, lucide: icon, size: 10).labelStyle(TightLabel())
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }
}

/// Title, explanation, error and buttons of a small settings sheet.
struct SettingSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let about: String
    var width: CGFloat = 440
    /// A button that takes the setting away, when there is one.
    var clear: (title: LocalizedStringKey, act: () async -> String?)?
    var canSave = true
    let save: () async -> String?
    @ViewBuilder let content: Content
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 22, weight: .bold, design: .rounded)).fixedSize(horizontal: false, vertical: true)
            Text(about).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            content.disabled(working)
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if let clear {
                    Button(clear.title, role: .destructive) { run(clear.act) }.glassButton().disabled(working)
                }
                if working { ProgressView().controlSize(.small).padding(.leading, 4) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button("Save") { run(save) }
                    .keyboardShortcut(.defaultAction).glassButton(prominent: true).disabled(working || !canSave)
            }
        }
        .padding(24)
        .frame(width: width)
        .glassSheet()
    }

    private func run(_ act: @escaping () async -> String?) {
        guard !working else { return }
        working = true; error = nil
        Task {
            error = await act()
            working = false
            if error == nil { dismiss() }
        }
    }
}

/// The name shown for a device instead of its own.
struct LabelSheet: View {
    @EnvironmentObject var m: Model
    let server: String
    let device: String
    @State private var text = ""

    private var now: String? { m.deviceLabel(device, server: server) }
    private var bad: Bool { !text.isEmpty && ServerText.clean(text) == nil }

    var body: some View {
        SettingSheet(title: String(localized: "Label for \(device)"),
                     about: String(localized: "A name to show instead, in any language: “Living room TV”. The device's own name stays in its profiles and commands. The label is kept on \(server), so the iPhone shows it too."),
                     clear: now == nil ? nil : ("Remove Label", { await m.deviceChange(["label", server, device, "--clear"], server: server, label: String(localized: "Removing the label…")) }),
                     canSave: ServerText.clean(text) != nil,
                     save: { await m.deviceChange(["label", server, device, ServerText.clean(text) ?? ""], server: server, label: String(localized: "Saving the label…")) }) {
            TextField("Living room TV", text: $text).textFieldStyle(.roundedBorder).accessibilityLabel("Label")
            if bad { Text("Up to 40 characters, not starting with - or @, and not “none”.").font(.caption).foregroundStyle(.red) }
        }
        .onAppear { text = now ?? "" }
    }
}

struct SpeedCapSheet: View {
    @EnvironmentObject var m: Model
    let server: String
    let device: String
    @State private var down = ""
    @State private var up = ""

    private var now: SpeedCap? { m.usageByServer[server]?.caps[device] }
    private var args: (down: String, up: String)? {
        guard let d = SpeedCap.argument(down), let u = SpeedCap.argument(up) else { return nil }
        return (d, u)
    }

    var body: some View {
        SettingSheet(title: String(localized: "Speed Cap for \(m.fullTitle(device, server: server))"),
                     about: String(localized: "The most it gets from \(server), at any time. It works on OpenVPN and WireGuard; Reality and the add-on VPNs aren't capped."),
                     clear: now == nil ? nil : ("No Cap", clear),
                     canSave: args != nil && !(args?.down == "0" && args?.up == "0" && now == nil),
                     save: save) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                row(String(localized: "Download"), $down)
                row(String(localized: "Upload"), $up)
            }
            .padding(14).glassPanel(16)
            Text(args == nil ? "Enter a speed from 0.1 to 10000, or leave it empty for no cap." : "Leave one empty for no cap in that direction. 25 Mbit/s is enough for 4K video; 8 is about 1 MB a second.")
                .font(.caption).foregroundStyle(args == nil ? Color.red : .secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            guard let c = now else { return }
            down = c.down > 0 ? SpeedCap.mbit(c.down) : ""; up = c.up > 0 ? SpeedCap.mbit(c.up) : ""
        }
    }

    private func row(_ title: String, _ value: Binding<String>) -> some View {
        GridRow {
            Text(title)
            HStack(spacing: 6) {
                TextField("no cap", text: value).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 90)
                    .accessibilityLabel(title)
                Text(verbatim: "Mbit/s").foregroundStyle(.secondary)
            }
        }
    }

    private func clear() async -> String? {
        await m.deviceChange(["cap", server, device, "--clear"], server: server, label: String(localized: "Removing the speed cap…"))
    }
    private func save() async -> String? {
        guard let a = args else { return nil }
        if a.down == "0", a.up == "0" { return await clear() }
        return await m.deviceChange(["cap", server, device, "--down", a.down, "--up", a.up], server: server, label: String(localized: "Saving the speed cap…"))
    }
}

/// When a device has internet: up to 7 rules of days and times.
struct HoursSheet: View {
    @EnvironmentObject var m: Model
    let server: String
    let device: String
    @State private var rules: [InternetHours.Rule] = []

    private var now: InternetHours? { m.usageByServer[server]?.hours[device] }

    var body: some View {
        SettingSheet(title: String(localized: "Internet Hours for \(m.fullTitle(device, server: server))"),
                     about: String(localized: "When it has internet. Outside these times it's paused on every VPN on \(server): it stays connected, and it's back on its own."),
                     width: 560,
                     clear: now == nil ? nil : ("Always On", { await m.deviceChange(["hours", server, device, "always"], server: server, label: String(localized: "Removing the internet hours…")) }),
                     canSave: !rules.isEmpty,
                     save: { await m.deviceChange(["hours", server, device, InternetHours(rules: rules).spec], server: server, label: String(localized: "Saving the internet hours…")) }) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach($rules) { $r in
                    HStack(spacing: 8) {
                        dayPicker("First day", $r.from, 1...7).onChange(of: r.from) { if r.to < r.from { r.to = r.from } }
                        Text(verbatim: "–").foregroundStyle(.secondary)
                        dayPicker("Last day", $r.to, r.from...7)
                        Spacer(minLength: 4)
                        time("From", $r.start)
                        Text(verbatim: "–").foregroundStyle(.secondary)
                        time("To", $r.end)
                        Button { rules.removeAll { $0.id == r.id } } label: { LucideIcon("x", size: 13) }
                            .buttonStyle(.borderless).foregroundStyle(.secondary)
                            .help("Remove this time").accessibilityLabel("Remove this time")
                    }
                    if let n = note(r) { Text(n).font(.caption).foregroundStyle(.secondary) }
                }
                Button { add() } label: { Label("Add a Time", lucide: "plus", size: 12) }
                    .controlSize(.small).disabled(rules.count >= InternetHours.most)
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).glassPanel(16)
            Text("Times follow this Mac's time zone (\(TimeZone.current.identifier)), which is sent to the server when you save. A limit, a last day or a pause of yours still counts inside them.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            rules = now?.rules ?? [InternetHours.Rule(from: 1, to: 5, start: 7 * 60, end: 22 * 60), InternetHours.Rule(from: 6, to: 7, start: 8 * 60, end: 23 * 60)]
        }
    }

    private func add() { rules.append(InternetHours.Rule()) }

    private func note(_ r: InternetHours.Rule) -> String? {
        if r.end == 1440 { return nil }
        return r.end <= r.start ? String(localized: "Past midnight: until \(InternetHours.Rule.clock(r.end)) the next day.") : nil
    }

    private func dayPicker(_ title: LocalizedStringKey, _ v: Binding<Int>, _ days: ClosedRange<Int>) -> some View {
        Picker(title, selection: v) { ForEach(Array(days), id: \.self) { Text(verbatim: InternetHours.day($0)).tag($0) } }.menuInk()
            .labelsHidden().frame(width: 84)
    }

    /// Midnight as an end is the end of the day: 24:00.
    private func time(_ title: LocalizedStringKey, _ v: Binding<Int>) -> some View {
        let isEnd = title == "To"
        let day = Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 15)) ?? Date()
        return DatePicker(title, selection: Binding(
            get: { Calendar.current.date(byAdding: .minute, value: v.wrappedValue % 1440, to: day) ?? day },
            set: { d in
                let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                let mins = (c.hour ?? 0) * 60 + (c.minute ?? 0)
                v.wrappedValue = isEnd && mins == 0 ? 1440 : mins
            }), displayedComponents: .hourAndMinute)
            .datePickerStyle(.stepperField).labelsHidden().fixedSize()
    }
}

/// How many places at once a device may be in use from (vpn-usage places), or how many of a person's devices may be in
/// use at once (vpn-usage person-places; `person`: "device" is their name).
struct PlacesSheet: View {
    @EnvironmentObject var m: Model
    let server: String
    let device: String
    var person = false
    @State private var count = 2
    @State private var pauses = false

    private var now: PlacesLimit? {
        let u = m.usageByServer[server]
        return person ? u?.personPlaces[device] : u?.places[device]
    }
    private var words: [String] { person ? ["person", server, "places", device] : ["places", server, device] }

    var body: some View {
        SettingSheet(title: person ? String(localized: "Devices at Once for \(device)") : String(localized: "Places at Once for \(m.fullTitle(device, server: server))"),
                     about: person ? String(localized: "How many of \(device)'s devices may be in use at the same time. A device in use from two places counts as two. One that is connected counts, even when nobody is using it.")
                        : String(localized: "How many places may use \(m.fullTitle(device, server: server))'s VPN at the same time. It takes 10 to 40 minutes to be sure, so a phone that changes networks isn't taken for two. People behind one router count as one place."),
                     clear: now == nil ? nil : ("No Limit", { await m.deviceChange(words + ["none"], server: server, label: String(localized: "Removing the limit…")) }),
                     save: { await m.deviceChange(words + [String(count), "--action", pauses ? "pause" : "alert"], server: server, label: String(localized: "Saving the limit…")) }) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("At most")
                    Picker("At most", selection: $count) { ForEach(1...PlacesLimit.most, id: \.self) { Text(verbatim: String($0)).tag($0) } }
                        .menuInk().labelsHidden().fixedSize()
                }
                Text("When there are more:")
                Picker("When there are more:", selection: $pauses) {
                    Text("Only tell me").tag(false)
                    Text(person ? "Pause their devices" : "Pause it").tag(true)
                }
                .pickerStyle(.radioGroup).labelsHidden()
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).glassPanel(16)
            if count == 1 {
                Text("With 1, a phone that keeps switching between Wi-Fi and mobile data can look like two places. 2 is safer.")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            guard let l = now else { return }
            count = min(max(l.max, 1), PlacesLimit.most); pauses = l.pauses
        }
    }
}

/// China direct: profiles that send China's addresses around the VPN (vpn-sync split).
struct SplitSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let server: String
    let device: String
    @State private var working = false
    @State private var error: String?

    private var made: [URL] {
        guard let f = m.folder?.appendingPathComponent("Split") else { return [] }
        return ["conf", "ovpn"].map { f.appendingPathComponent("\(device).\($0)") }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("China-Direct Profiles").font(.system(size: 22, weight: .bold, design: .rounded))
            Text("Makes extra profiles for \(m.fullTitle(device, server: server)): addresses in China go out directly, everything else through \(server). The smallest Chinese ranges still use the VPN, which does no harm.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                fileRow("\(device).conf", String(localized: "for the WireGuard app on every system"))
                fileRow("\(device).ovpn", String(localized: "for OpenVPN Connect"))
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).glassPanel(16)
            Text("Send the file itself, with AirDrop for example: the list is too long for a QR code. Use it instead of the usual profile, with the same keys, so don't turn both on at once. Sync keeps the files up to date. Reality and the add-on apps have their own rules for this.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !GeoDB.shared.available {
                Text("This needs the table of countries: Settings → General → Download Table.").font(.callout).foregroundStyle(.orange)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if !made.isEmpty {
                    Button("Show in Finder") { Outside.reveal(made) }
                }
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button(made.isEmpty ? "Make Profiles" : "Make Again") { make() }
                    .keyboardShortcut(.defaultAction).glassButton(prominent: true).disabled(working)
            }
        }
        .padding(24)
        .frame(width: 500)
        .glassSheet()
    }

    private func fileRow(_ name: String, _ note: String) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: name).font(.system(.callout, design: .monospaced))
            Text(note).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func make() {
        working = true; error = nil
        Task {
            let (code, out) = await m.cli(["split", server, device], label: String(localized: "Making China-direct profiles…"))
            working = false
            guard code == 0 else { error = m.toolError(server, out); return }
            let said = out.split(separator: "\n").filter { $0.hasPrefix("SPLIT=") }.map { URL(fileURLWithPath: String($0.dropFirst(6))) }
            let files = said.isEmpty ? made : said
            if files.isEmpty { error = String(localized: "No file was made: \(device) has no WireGuard or OpenVPN profile here. Press Sync Now first.") }
            else { Outside.reveal(files); dismiss() }
        }
    }
}
