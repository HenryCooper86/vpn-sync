// People on a server: whoever uses the devices, with their data together, a limit, a last day and
// pausing for all of their devices (vpn-usage person…).
import SwiftUI

struct PeopleSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    @ObservedObject var live: ServerLive
    @State private var adding = false

    var body: some View {
        NavigationStack {
            List {
                Group {
                    let people = live.usage?.people ?? []
                    if people.isEmpty {
                        Text("No one yet. Give a device to a person here or on the device's page.").foregroundStyle(.secondary)
                    }
                    ForEach(people, id: \.name) { p in
                        NavigationLink(value: p.name) { PersonRow(name: p.name, devices: p.devices, live: live) }
                    }
                    Section { Button("Add Person…", systemImage: "person.badge.plus") { adding = true } }
                        footer: { Text("A person's devices can share a data limit and a last day, and be paused together. Names stay on the server.") }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle("People")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .navigationDestination(for: String.self) { PersonView(server: server, person: $0, live: live) }
            .sheet(isPresented: $adding) { AssignSheet(server: server, person: nil, live: live) }
            .onChange(of: store.pendingImport) { _, d in if d != nil { adding = false } }
        }
        .toasts()
    }
}

private struct PersonRow: View {
    let name: String
    let devices: [String]
    @ObservedObject var live: ServerLive
    var body: some View {
        let u = live.usage ?? UsageState(), sum = u.usage(ofPerson: name)
        let online = devices.filter { live.isOnline($0) }.count
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(name).font(.body.weight(.semibold))
                if let p = devices.compactMap({ u.paused[$0] }).first(where: { $0.person == name }) { PausedBadge(info: p) }
                Spacer()
                if online > 0 { Text("\(online) online").font(.caption).foregroundStyle(Palette.online) }
            }
            Text(devices.map(u.title).joined(separator: listSep)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            HStack(spacing: 6) {
                Text("\(formatBytes(sum.today)) today, \(formatBytes(sum.month)) this month").font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                if let t = u.personLimits[name]?.tightest(sum) { UsageMeter(fraction: t.fraction, width: 40) }
            }
            if let last = u.expiryNote(ofPerson: name) {
                Text(last.text).font(.caption2).foregroundStyle(last.soon ? Color.orange : .secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

struct PersonView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    let person: String
    @ObservedObject var live: ServerLive
    @State private var busy = false
    @State private var limiting = false
    @State private var dating = false
    @State private var placing = false
    @State private var assigning = false
    @State private var confirmClear = false

    var body: some View {
        let u = live.usage ?? UsageState(), sum = u.usage(ofPerson: person)
        let devices = u.people.first { $0.name == person }?.devices ?? []
        let limit = u.personLimits[person]
        let pauses = devices.compactMap { u.paused[$0] }
        List {
            Group {
                Section("Data of all devices") {
                    LabeledContent("Today", value: formatBytes(sum.today))
                    LabeledContent("This month", value: formatBytes(sum.month))
                    if let limit {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(limit.summary).font(.subheadline)
                            if let t = limit.tightest(sum) {
                                HStack { UsageMeter(fraction: t.fraction, width: 120); Text(t.text).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                    if let l = u.personPlaces[person] { LabeledContent("Devices at once", value: l.summary) }
                    if let p = pauses.first(where: { $0.person == person }) { Label(p.label, systemImage: "pause.circle.fill").foregroundStyle(.orange) }
                    if let last = u.expiryNote(ofPerson: person) { LabeledContent("Internet", value: last.text) }
                }
                Section {
                    if pauses.count < devices.count || pauses.contains(where: { $0.person != person || $0.reason != "manual" }) {
                        Button("Pause All Devices", systemImage: "pause") { run("person-pause", String(localized: "\(person)'s devices are paused.")) }
                    }
                    if pauses.contains(where: { $0.person == person && $0.reason != "expired" }) {
                        Button("Resume All Devices", systemImage: "play") { run("person-resume", String(localized: "\(person)'s devices have internet again.")) }
                    }
                    Button(u.personExpiry[person] == nil ? String(localized: "Set Last Day…") : String(localized: "Change Last Day…"), systemImage: "calendar") { dating = true }
                    Button(limit == nil ? String(localized: "Set Usage Limit…") : String(localized: "Edit Usage Limit…"), systemImage: "gauge.with.dots.needle.50percent") { limiting = true }
                    Button("Devices at Once…", systemImage: "mappin.and.ellipse") { placing = true }
                    if limit != nil {
                        Button("Remove Limit", systemImage: "xmark.circle", role: .destructive) { confirmClear = true }
                            .confirmationDialog("Remove the usage limit for \(person)?", isPresented: $confirmClear, titleVisibility: .visible) {
                                Button("Remove Limit", role: .destructive) { run("person-limit", String(localized: "\(person) has no usage limit now."), " --clear") }
                            } message: { Text("If this limit paused the devices, they get internet again. Each device's own limit stays.") }
                    }
                }
                Section("Devices") {
                    ForEach(devices, id: \.self) { d in
                        DeviceRow(device: DeviceInfo(name: d), live: live, showChevron: false)
                            .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 12))
                    }
                    Button("Choose Devices…", systemImage: "checklist") { assigning = true }
                }
            }
            .listRowBackground(Dusk.panel)
        }
        .duskList()
        .navigationTitle(person)
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busy)
        .overlay { if busy { ProgressView() } }
        .sheet(isPresented: $limiting) { LimitSheet(server: server, target: .person(person), live: live) }
        .sheet(isPresented: $dating) { LastDaySheet(server: server, target: .person(person), live: live) }
        .sheet(isPresented: $placing) { DeviceRuleSheet(rule: .places, server: server, device: person, live: live, person: true) }
        .sheet(isPresented: $assigning) { AssignSheet(server: server, person: person, live: live) }
        .onChange(of: store.pendingImport) { _, d in if d != nil { limiting = false; dating = false; placing = false; assigning = false } }
        .onChange(of: devices.isEmpty) { _, gone in if gone { dismiss() } }
    }

    private func run(_ command: String, _ done: String, _ more: String = "") {
        busy = true
        store.change {
            defer { busy = false }
            do {
                _ = try await store.newTool(server, "vpn-usage", command, shellQuoted(person) + more)
                store.show(done)
            } catch { store.show(error.localizedDescription) }
            await live.refreshUsage()
        }
    }
}

/// Which devices are a person's. `person` nil: a new one.
private struct AssignSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    let person: String?
    @ObservedObject var live: ServerLive
    @State private var name = ""
    @State private var chosen: Set<String> = []
    @State private var working = false
    @State private var error: String?

    private var who: String? { person ?? ServerText.clean(name) }
    private var taken: Bool { person == nil && live.usage?.people.contains { $0.name.lowercased() == who?.lowercased() } == true }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if person == nil {
                        Section { TextField("Name", text: $name) }
                            footer: { if taken { Text("There's already a person with this name.").foregroundStyle(.red) } }
                    }
                    Section {
                        ForEach(live.allDevices) { d in
                            Button {
                                if chosen.contains(d.name) { chosen.remove(d.name) } else { chosen.insert(d.name) }
                            } label: {
                                HStack {
                                    Image(systemName: chosen.contains(d.name) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(chosen.contains(d.name) ? Color.accentColor : .secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(live.title(d.name))
                                        if live.title(d.name) != d.name { Text(d.name).font(.caption).foregroundStyle(.secondary) }
                                    }
                                    Spacer()
                                    if let p = live.usage?.person[d.name], p != person { Text(p).font(.caption).foregroundStyle(.secondary) }
                                }
                                .contentShape(Rectangle())
                            }
                            .tint(.primary)
                            .accessibilityAddTraits(chosen.contains(d.name) ? .isSelected : [])
                        }
                    } header: { Text("Devices") } footer: {
                        Text(person == nil ? "A device belongs to one person; choosing someone else's device moves it."
                             : "A device belongs to one person; choosing someone else's device moves it. A person with no devices left is gone, with the limit and last day.")
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle(person ?? String(localized: "Add Person"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(who == nil || taken || (person == nil && chosen.isEmpty)) }
            }
            .disabled(working)
            .overlay { if working { ProgressView() } }
            .onAppear { if let person { chosen = Set(live.usage?.people.first { $0.name == person }?.devices ?? []) } }
        }
        .interactiveDismissDisabled(working)
    }

    private func save() {
        guard let who else { return }
        let had = Set(live.usage?.people.first { $0.name == who }?.devices ?? [])
        working = true; error = nil
        store.change {
            defer { working = false }
            do {
                // the new ones first: a person with no devices left loses its limit and last day
                for d in chosen.subtracting(had).sorted() { _ = try await store.newTool(server, "vpn-usage", "person", "\(shellQuoted(d)) \(shellQuoted(who))") }
                for d in had.subtracting(chosen).sorted() { _ = try await store.newTool(server, "vpn-usage", "person", "\(shellQuoted(d)) none") }
                await live.refreshUsage()
                store.show(String(localized: "Saved for \(who)."))
                dismiss()
            } catch {
                await live.refreshUsage()         // some may have been saved before the failure
                self.error = error.localizedDescription
            }
        }
    }
}
