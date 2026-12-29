// A device's label, person, speed cap, internet hours and places at once (vpn-usage label, person, cap,
// hours, places): the section on its page and the editors. The last one also edits how many of a person's
// devices may be in use at once (vpn-usage person-places).
import SwiftUI

enum DeviceRule: String, Identifiable { case label, person, cap, hours, places; var id: String { rawValue } }

struct DeviceRulesSection: View {
    let device: String
    @ObservedObject var live: ServerLive
    @Binding var editing: DeviceRule?
    /// Which sites use the VPN on it (SitesViews.swift).
    var chooseSites: () -> Void
    /// In through one server and out through another (TwoServersViews.swift).
    var twoServers: () -> Void

    var body: some View {
        let u = live.usage
        Section {
            row("Label", "tag", u?.labels[device], .label)
            row("Person", "person", u?.person[device], .person)
            row("Speed cap", "speedometer", u?.caps[device]?.summary, .cap)
            row("Internet hours", "clock", u?.hours[device]?.summary, .hours)
            row("Places at once", "mappin.and.ellipse", u?.places[device]?.summary, .places)
            page("Choose Sites", "globe", chooseSites)
            page("Two Servers in a Row", "server.rack", twoServers)
        } header: { Text("Name and rules") }
    }

    private func page(_ title: LocalizedStringKey, _ symbol: String, _ open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer(minLength: 12)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .tint(.primary)
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, _ value: String?, _ rule: DeviceRule) -> some View {
        Button { editing = rule } label: {
            HStack {
                Label(title, systemImage: symbol)
                Spacer(minLength: 12)
                Text(value ?? String(localized: "None", comment: "A device has no label, person, speed cap, internet hours or limit of places"))
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .tint(.primary)
    }
}

struct DeviceRuleSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let rule: DeviceRule
    let server: String
    let device: String
    @ObservedObject var live: ServerLive
    /// "device" is a person: how many of their devices may be in use at once (only .places).
    var person = false
    @State private var count = 2
    @State private var pauses = false
    @State private var text = ""
    @State private var down = ""
    @State private var up = ""
    @State private var hours = InternetHours(rules: [])
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    switch rule {
                    case .label: labelForm
                    case .person: personForm
                    case .cap: capForm
                    case .hours: hoursForm
                    case .places: placesForm
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .navigationTitle(heading)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(arguments == nil) }
            }
            .disabled(working)
            .overlay { if working { ProgressView() } }
            .onAppear(perform: load)
        }
        // (the hours and the places have more than half a small iPhone's screen holds)
        .presentationDetents(rule == .hours || rule == .places ? [.large] : [.medium, .large])
        .interactiveDismissDisabled(working)
        .onChange(of: store.pendingImport) { _, d in if d != nil { dismiss() } }
    }

    private var heading: LocalizedStringKey {
        switch rule {
        case .label: "Label"
        case .person: "Person"
        case .cap: "Speed cap"
        case .hours: "Internet hours"
        case .places: person ? "Devices at once" : "Places at once"
        }
    }

    // MARK: forms

    private var labelForm: some View {
        Section {
            TextField("Label, e.g. Mum's phone", text: $text).submitLabel(.done).onSubmit { if arguments != nil { save() } }
            if live.usage?.labels[device] != nil { Button("No Label", role: .destructive) { text = "" ; save() } }
        } footer: { Text("Shown instead of \(device), which stays its name on the server and in its profiles. At most 40 characters.") }
    }

    @ViewBuilder private var personForm: some View {
        Section {
            TextField("Name", text: $text).submitLabel(.done).onSubmit { if arguments != nil { save() } }
        } footer: { Text("Whoever uses the device. A person's devices can share a data limit and a last day, and be paused together.") }
        let people = live.usage?.people.map(\.name) ?? []
        if !people.isEmpty {
            Section("People on \(server)") {
                ForEach(people, id: \.self) { p in
                    Button { text = p } label: {
                        HStack { Text(p); Spacer(); if text == p { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) } }
                            .contentShape(Rectangle())
                    }
                    .tint(.primary)
                    .accessibilityAddTraits(text == p ? .isSelected : [])
                }
            }
        }
        if live.usage?.person[device] != nil {
            Section { Button("No Person", role: .destructive) { text = ""; save() } }
        }
    }

    private var capForm: some View {
        Section {
            speed("Download", $down)
            speed("Upload", $up)
            if live.usage?.caps[device] != nil { Button("No Speed Cap", role: .destructive) { down = ""; up = ""; save() } }
        } footer: { Text("The fastest it gets on WireGuard and OpenVPN; leave one empty for no cap. Reality and the add-on VPNs aren't capped.") }
    }

    private func speed(_ title: LocalizedStringKey, _ value: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("No cap", text: value).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 110)
                .accessibilityLabel(title)
            Text(verbatim: "Mbit/s").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var hoursForm: some View {
        ForEach($hours.rules) { $r in
            Section {
                Picker("From", selection: $r.from) { days }
                Picker("To", selection: $r.to) { days }
                DatePicker("Starts", selection: clock($r.start), displayedComponents: .hourAndMinute)
                DatePicker("Ends", selection: clock($r.end, end: true), displayedComponents: .hourAndMinute)
                Button("Remove These Hours", role: .destructive) { hours.rules.removeAll { $0.id == r.id } }
            } footer: {
                if r.end <= r.start { Text("Runs past midnight, into the next day.") }
                else if r.end == 1440 { Text("Until midnight.") }
            }
            .onChange(of: r.from) { if r.to < r.from { r.to = r.from } }
            .onChange(of: r.to) { if r.to < r.from { r.from = r.to } }
        }
        Section {
            Button("Add Hours", systemImage: "plus") {
                let weekend = hours.rules.contains { $0.to == 5 } && !hours.rules.contains { $0.to > 5 }
                hours.rules.append(.init(from: weekend ? 6 : 1, to: hours.rules.isEmpty ? 5 : 7))
            }
            .disabled(hours.rules.count >= InternetHours.most)
            if live.usage?.hours[device] != nil { Button("Always On", role: .destructive) { hours.rules = []; save() } }
        } footer: {
            Text("It has internet during these hours and is paused outside them. Times follow this iPhone's time zone (\(TimeZone.current.identifier)). Resuming it outside them lasts until its next hours begin.")
        }
    }

    private var days: some View { ForEach(1...7, id: \.self) { Text(InternetHours.day($0)).tag($0) } }

    /// Minutes as a time of day. An end at 00:00 is midnight at the end of the day (24:00).
    private func clock(_ m: Binding<Int>, end: Bool = false) -> Binding<Date> {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        // a day without a clock change, so every time of it exists
        let base = cal.date(from: DateComponents(year: 2024, month: 1, day: 10)) ?? Date()
        return Binding {
            cal.date(byAdding: .minute, value: m.wrappedValue % 1440, to: base) ?? base
        } set: {
            let c = cal.dateComponents([.hour, .minute], from: $0), v = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            m.wrappedValue = end && v == 0 ? 1440 : v
        }
    }

    private var placesNow: PlacesLimit? { person ? live.usage?.personPlaces[device] : live.usage?.places[device] }

    @ViewBuilder private var placesForm: some View {
        Section {
            Picker("At most", selection: $count) { ForEach(1...PlacesLimit.most, id: \.self) { Text(verbatim: String($0)).tag($0) } }
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if person { Text("How many of \(device)'s devices may be in use at the same time. A device in use from two places counts as two. One that is connected counts, even when nobody is using it.") }
                else { Text("How many places may use \(live.title(device))'s VPN at the same time. It takes 10 to 40 minutes to be sure, so a phone that changes networks isn't taken for two. People behind one router count as one place.") }
                if count == 1 { Text("With 1, a phone that keeps switching between Wi-Fi and mobile data can look like two places. 2 is safer.").foregroundStyle(.orange) }
            }
        }
        Section("When there are more:") {
            Picker("When there are more:", selection: $pauses) {
                Text("Only tell me").tag(false)
                Text(person ? "Pause their devices" : "Pause it").tag(true)
            }
            .pickerStyle(.inline).labelsHidden()
        }
        if placesNow != nil {
            Section { Button("No Limit", role: .destructive) { save("none") } }
        }
    }

    // MARK: saving

    private func load() {
        let u = live.usage
        switch rule {
        case .label: text = u?.labels[device] ?? ""
        case .person: text = u?.person[device] ?? ""
        case .cap:
            let c = u?.caps[device] ?? SpeedCap()
            down = c.down > 0 ? SpeedCap.mbit(c.down) : ""
            up = c.up > 0 ? SpeedCap.mbit(c.up) : ""
        case .hours: hours = u?.hours[device] ?? InternetHours(rules: [.init(from: 1, to: 5)])
        case .places:
            guard let l = placesNow else { return }
            count = min(max(l.max, 1), PlacesLimit.most); pauses = l.pauses
        }
    }

    /// What follows the device's name on the server; nil while what's typed can't be saved.
    private var arguments: String? {
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch rule {
        case .label: return empty ? "--clear" : ServerText.clean(text).map(shellQuoted)
        case .person:
            // "alex" for an "Alex" who's there already is Alex, not a second person
            return empty ? "none" : ServerText.clean(text).map { n in
                shellQuoted(live.usage?.people.first { $0.name.lowercased() == n.lowercased() }?.name ?? n)
            }
        case .cap:
            guard let d = SpeedCap.argument(down), let u = SpeedCap.argument(up) else { return nil }
            return d == "0" && u == "0" ? "--clear" : "--down \(d) --up \(u)"
        case .hours:
            if hours.rules.isEmpty { return "always" + timeZoneArg }
            guard InternetHours(spec: hours.spec) != nil else { return nil }
            return shellQuoted(hours.spec) + timeZoneArg
        case .places: return "\(count) --action \(pauses ? "pause" : "alert")"
        }
    }

    private func save(_ what: String? = nil) {
        guard let a = what ?? arguments else { return }
        working = true; error = nil
        store.change {
            defer { working = false }
            do {
                _ = try await store.newTool(server, "vpn-usage", person ? "person-places" : rule.rawValue, "\(shellQuoted(device)) \(a)")
                await live.refreshUsage()
                store.show(String(localized: "Saved for \(person ? device : live.title(device))."))
                dismiss()
            } catch {
                if answerLost(error) { await live.refreshUsage() }       // it may be set all the same
                self.error = error.localizedDescription
            }
        }
    }
}
