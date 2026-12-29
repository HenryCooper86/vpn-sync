// People (vpn-usage person): devices that belong to one person, with their data together, a limit and a
// last day for all of them, and pausing them all at once. Kept on the server.
import SwiftUI

extension Model {
    func resume(_ device: String, _ p: PauseInfo, server s: String? = nil) async {
        if p.reason == "manual", let person = p.person { await setPersonPaused(person, false, server: s ?? server) }
        else { await setPaused(device, false, server: s) }
    }

    func setPersonPaused(_ person: String, _ pause: Bool, server s: String) async {
        let (code, out) = await cli(["person", s, pause ? "pause" : "resume", person],
                                    label: pause ? String(localized: "Pausing \(person)'s devices…") : String(localized: "Resuming \(person)'s devices…"))
        if code == 0 {
            notices = [pause ? String(localized: "\(person)'s devices are paused: they stay connected but get no internet until you resume them.")
                             : String(localized: "\(person)'s devices have internet again.")]
        } else {
            setFailed(code, pause ? String(localized: "Pause failed: \(toolError(s, out))") : String(localized: "Resume failed: \(toolError(s, out))"))
        }
        await refreshUsage(s)
    }

    /// nil: nobody's. Why it failed, or nil.
    func setPerson(_ device: String, _ person: String?, server s: String) async -> String? {
        await deviceChange(["person", s, "set", device, person ?? "none"], server: s,
                           label: person.map { String(localized: "Giving \(device) to \($0)…") } ?? String(localized: "Removing \(device) from its person…"))
    }
}

extension UsageState {
    /// Some of a person's devices are paused as the person's (not by their last day: that needs a later one).
    func personPaused(_ p: String) -> Bool { paused.contains { $0.value.person == p && $0.value.reason != "expired" && person[$0.key] == p } }
    func pausedCount(ofPerson p: String) -> Int { paused.keys.filter { person[$0] == p }.count }
}

/// People and grouping, in the device toolbar.
struct PeopleMenuItems: View {
    @EnvironmentObject var m: Model
    @AppStorage("groupByPerson") private var grouped = false
    var body: some View {
        Button("People…") { m.open(.people) }
        Toggle("Group by Person", isOn: $grouped)
            .disabled(m.usage?.person.isEmpty ?? true)
    }
}

/// A person's name over their devices in the list; nil: devices that are nobody's.
struct PersonHeader: View {
    @EnvironmentObject var m: Model
    let person: String?
    var body: some View {
        HStack(spacing: 8) {
            LucideIcon("user", size: 12).foregroundStyle(.secondary)
            Text(person ?? String(localized: "Nobody's")).font(.system(.callout, design: .rounded).weight(.semibold))
                .foregroundStyle(person == nil ? .secondary : .primary).lineLimit(1)
            if let person, let u = m.usage { PersonData(person: person, usage: u) }
            Spacer(minLength: 6)
            if let person {
                Menu { PersonMenuItems(m: m, server: m.server, person: person) } label: {
                    LucideIcon("ellipsis", size: 13, label: String(localized: "More for \(person)")).foregroundStyle(.secondary).frame(width: 20, height: 18)
                }
                .fullLabelMenu().disabled(m.busy)
                .accessibilityLabel("More for \(person)")
            }
        }
        .padding(.horizontal, 6).padding(.top, 14).padding(.bottom, 2)
        .accessibilityAddTraits(.isHeader)
    }
}

/// "1.2 GB today, 8.4 GB this month", the limit's meter, the last day.
struct PersonData: View {
    let person: String
    let usage: UsageState
    var body: some View {
        let used = usage.usage(ofPerson: person)
        HStack(spacing: 8) {
            Text("\(formatBytes(used.today)) today, \(formatBytes(used.month)) this month")
            if let (f, text) = usage.personLimits[person]?.tightest(used) {
                UsageMeter(fraction: f)
                Text(text)
            }
            if let d = usage.expiryNote(ofPerson: person) { Text(d.text).foregroundStyle(d.soon ? Color.orange : .secondary) }
            if let l = usage.personPlaces[person] {
                Label(l.summary, lucide: "monitor-smartphone", size: 10).labelStyle(TightLabel()).help("Devices at once")
            }
        }
        .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
    }
}

struct PersonMenuItems: View {
    @ObservedObject var m: Model
    let server: String
    let person: String
    /// Opens the limit sheet over another sheet instead of in the main window.
    var onEdit: ((LimitTarget) -> Void)? = nil
    var body: some View {
        let u = m.usageByServer[server]
        if u?.personPaused(person) == true {
            Button("Resume All Devices") { Task { await m.setPersonPaused(person, false, server: server) } }.disabled(m.busy)
        } else {
            Button("Pause All Devices") { Task { await m.setPersonPaused(person, true, server: server) } }.disabled(m.busy)
        }
        Button(u?.personLimits[person] == nil ? "Set Usage Limit…" : "Edit Usage Limit…") { edit(LimitTarget(server: server, device: person, person: true)) }
        Button(u?.personExpiry[person] == nil ? "Set Last Day…" : "Change Last Day…") { edit(LimitTarget(server: server, device: person, lastDay: true, person: true)) }
        Button("Devices at Once…") { edit(LimitTarget(server: server, device: person, person: true, places: true)) }
    }
    private func edit(_ t: LimitTarget) { if let onEdit { onEdit(t) } else { m.limitTarget = t } }
}

struct PeopleSheet: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    let server: String
    @State private var editing: LimitTarget?
    @State private var adding = false
    @State private var newName = ""
    @State private var newDevice = ""
    @State private var error: String?
    @State private var removing: String?
    @State private var loading = true

    private var usage: UsageState? { m.usageByServer[server] }
    private var allDevices: [String] {
        var n = Set(usage?.usage.keys.map { $0 } ?? [])
        if server == m.server { n.formUnion(m.allDeviceNames) }
        n.formUnion(usage?.person.keys.map { $0 } ?? [])
        return n.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    private var nameProblem: String? {
        if newName.isEmpty { return nil }
        guard let n = ServerText.clean(newName) else { return String(localized: "Up to 40 characters, not starting with - or @, and not “none”.") }
        // (the server would keep "Alex" and "alex" apart; two people who differ only in case are one too many)
        return usage?.people.contains { $0.name.lowercased() == n.lowercased() } == true ? String(localized: "“\(n)” already exists.") : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("People on \(server)").font(.system(size: 22, weight: .bold, design: .rounded))
            Text("Devices that belong to one person count together: one limit, one last day, and one button to pause them all. A device keeps its own limits too.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let u = usage {
                let people = u.people
                if people.isEmpty {
                    Text("Nobody yet. Add a person, then give them their devices.").foregroundStyle(.secondary)
                } else {
                    ViewThatFits(in: .vertical) {
                        cards(people, u)
                        ScrollView { cards(people, u) }
                    }
                    .frame(maxHeight: 420)
                }
            } else if loading {
                HStack { ProgressView().controlSize(.small); Text("Checking \(server)…").foregroundStyle(.secondary) }
            } else {
                Text("Couldn't read usage from \(server). If it's reachable, run Set Up for it (Servers…) to install usage tracking.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if adding { addForm }
            if let error { Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if !adding {
                    Button { adding = true; newName = ""; newDevice = ""; error = nil } label: { Label("Add Person…", lucide: "plus") }.disabled(usage == nil)
                }
                if m.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(m.busy)
            }
        }
        .padding(24)
        .frame(width: 580)
        .glassSheet()
        .task { await m.refreshUsage(server); loading = false }
        .sheet(item: $editing) { LimitSheet(target: $0).environmentObject(m) }
        .alert("Remove \(removing ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { p in
            Button("Remove", role: .destructive) { Task { await remove(p) } }
            Button("Cancel", role: .cancel) {}
        } message: { p in
            Text("The devices stay, as nobody's. \(p)'s limit, last day and pause go.")
        }
    }

    private func cards(_ people: [(name: String, devices: [String])], _ u: UsageState) -> some View {
        VStack(alignment: .leading, spacing: 10) { ForEach(people, id: \.name) { p in card(p.name, p.devices, u) } }
    }

    private func card(_ person: String, _ devices: [String], _ u: UsageState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                LucideIcon("user", size: 14).foregroundStyle(.secondary)
                Text(verbatim: person).font(.system(.body, design: .rounded).weight(.semibold)).lineLimit(1)
                let n = u.pausedCount(ofPerson: person)
                if n > 0 { Text("\(n) paused").font(.caption.weight(.medium)).foregroundStyle(.orange) }
                Spacer(minLength: 6)
                Button(u.personPaused(person) ? "Resume All" : "Pause All") { Task { await m.setPersonPaused(person, !u.personPaused(person), server: server) } }
                    .controlSize(.small)
                Menu {
                    PersonMenuItems(m: m, server: server, person: person, onEdit: { editing = $0 })
                    Divider()
                    Button("Remove \(person)…", role: .destructive) { removing = person }
                } label: { LucideIcon("ellipsis", size: 13, label: String(localized: "More for \(person)")).foregroundStyle(.secondary).frame(width: 20, height: 18) }
                    .fullLabelMenu().accessibilityLabel("More for \(person)")
            }
            PersonData(person: person, usage: u)
            if let l = u.personLimits[person] { Text(l.summary).font(.caption).foregroundStyle(.secondary) }
            ForEach(devices, id: \.self) { d in
                HStack(spacing: 8) {
                    DeviceAvatar(name: d, online: m.watchers[server]?.lastSnapshot == nil ? nil : m.watchers[server]?.isOnline(d), size: 22,
                                 kind: server == m.server ? m.deviceKind(d) : .unknown)
                    DeviceTitle(name: d, label: u.labels[d], size: 13, weight: .medium)
                    if let p = u.paused[d] { PausedBadge(info: p) }
                    Spacer(minLength: 6)
                    Text("\(formatBytes(u.usage[d]?.today ?? 0)) today, \(formatBytes(u.usage[d]?.month ?? 0)) this month")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Button { Task { error = await m.setPerson(d, nil, server: server) } } label: { LucideIcon("x", size: 12) }
                        .buttonStyle(.borderless).foregroundStyle(.secondary)
                        .help("Take \(d) away from \(person)").accessibilityLabel("Take \(d) away from \(person)")
                }
            }
            Menu {
                deviceChoices(except: devices, u) { d in Task { error = await m.setPerson(d, person, server: server) } }
            } label: { Label("Add Device", lucide: "plus", size: 12) }
                .menuInk().menuIndicator(.hidden).fixedSize().controlSize(.small)
                .disabled(allDevices.count == devices.count)
        }
        .disabled(m.busy)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(16)
    }

    @ViewBuilder private func deviceChoices(except mine: [String], _ u: UsageState, _ pick: @escaping (String) -> Void) -> some View {
        ForEach(allDevices.filter { !mine.contains($0) }, id: \.self) { d in
            Button(u.person[d].map { String(localized: "\(m.fullTitle(d, server: server)), now \($0)'s") } ?? m.fullTitle(d, server: server)) { pick(d) }
        }
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Name", text: $newName).textFieldStyle(.roundedBorder).frame(width: 190)
                Picker("Device", selection: $newDevice) {
                    Text("Choose…").tag("")
                    ForEach(allDevices, id: \.self) { d in Text(verbatim: m.fullTitle(d, server: server)).tag(d) }
                }.menuInk()
                .labelsHidden().accessibilityLabel("Device")
                Button("Cancel") { adding = false }
                Button("Add") { Task { await add() } }
                    .glassButton(prominent: true)
                    .disabled(ServerText.clean(newName) == nil || nameProblem != nil || newDevice.isEmpty || m.busy)
            }
            Text(nameProblem ?? String(localized: "A person needs at least one device; add the others after that."))
                .font(.caption).foregroundStyle(nameProblem == nil ? Color.secondary : .red)
        }
        .padding(12).glassPanel(14)
    }

    private func add() async {
        guard let n = ServerText.clean(newName), !newDevice.isEmpty else { return }
        error = await m.setPerson(newDevice, n, server: server)
        if error == nil { adding = false }
    }

    private func remove(_ p: String) async {
        error = nil
        for d in usage?.people.first(where: { $0.name == p })?.devices ?? [] {
            error = await m.setPerson(d, nil, server: server)
            if error != nil { return }
        }
    }
}

/// Whose device it is.
struct PersonSheet: View {
    @EnvironmentObject var m: Model
    let server: String
    let device: String
    @State private var pick = ""          // "": nobody's; "new": the typed name
    @State private var name = ""

    private var usage: UsageState? { m.usageByServer[server] }
    private var now: String? { usage?.person[device] }
    private static let new = "@new"       // no person can be called this
    /// The new name; "alex" for an "Alex" who's there already is Alex, not a second person.
    private var typed: String? {
        ServerText.clean(name).map { n in usage?.people.first { $0.name.lowercased() == n.lowercased() }?.name ?? n }
    }

    var body: some View {
        SettingSheet(title: String(localized: "Whose device is \(m.fullTitle(device, server: server))?"),
                     about: String(localized: "Devices that belong to one person count together: one limit, one last day, and one button to pause them all. A device keeps its own limits too."),
                     canSave: pick == Self.new ? ServerText.clean(name) != nil : pick != (now ?? ""),
                     save: { await m.setPerson(device, pick == Self.new ? typed : pick.isEmpty ? nil : pick, server: server) }) {
            Picker("Person", selection: $pick) {
                Text("Nobody's").tag("")
                ForEach(usage?.people.map(\.name) ?? [], id: \.self) { Text(verbatim: $0).tag($0) }
                Text("New person").tag(Self.new)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            if pick == Self.new {
                TextField("Name", text: $name).textFieldStyle(.roundedBorder)
                if !name.isEmpty, ServerText.clean(name) == nil {
                    Text("Up to 40 characters, not starting with - or @, and not “none”.").font(.caption).foregroundStyle(.red)
                }
            }
            if let p = now, let u = usage, (u.personLimits[p] != nil || u.personExpiry[p] != nil), u.person.values.filter({ $0 == p }).count == 1 {
                Text("It's \(p)'s only device: if it goes, so do \(p)'s limit and last day.").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { pick = now ?? (usage?.people.isEmpty ?? true ? Self.new : "") }
    }
}
