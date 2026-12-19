// What the owner tells everyone on their devices' pages (vpn-sub notice, contact): a message, for how long, and
// where to ask. From the server's menu, while its subscriptions are on: the pages are served with them.
import SwiftUI

struct NoticeSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let server: String
    /// What the server has.
    @State private var was: PageNotice?
    @State private var text = ""
    @State private var days = 0
    @State private var contact = ""
    @State private var working = false
    @State private var error: String?

    private var clean: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var noContact: Bool { contact.trimmingCharacters(in: .whitespaces).isEmpty }
    /// As the server gets it; nil: it isn't an address.
    private var contactAddress: String? { noContact ? "" : PageNotice.contact(contact) }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if was != nil {
                        Section {
                            TextField("Message", text: $text, axis: .vertical).lineLimit(3...10)
                        } header: { Text("Message on \(server)'s Pages").textCase(nil) } footer: {
                            if clean.count > PageNotice.longest { Text("Up to \(PageNotice.longest) characters; this is \(clean.count).").foregroundStyle(.red) }
                            else { Text(PageNotice.about) }
                        }
                        Section {
                            Picker("Show it", selection: $days) {
                                Text("until I remove it").tag(0); Text("for a day").tag(1); Text("for 3 days").tag(3); Text("for a week").tag(7); Text("for 30 days").tag(30)
                            }
                        } footer: {
                            if let u = was?.until { Text("(now until \(u.formatted(date: .abbreviated, time: .shortened)))") }
                        }
                        Section {
                            TextField("https://t.me/you or you@example.com", text: $contact)
                                .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                                .accessibilityLabel("Contact")
                        } header: { Text("Where they can ask you") } footer: {
                            Text(contactAddress != nil ? "A link at the foot of every page. Leave it empty for none." : "A web address (https://) or a mail address.")
                                .foregroundStyle(contactAddress != nil ? Color.secondary : .red)
                        }
                        if was?.text.isEmpty == false {
                            Button("Remove Message", role: .destructive) { save(text: "", contact: nil) }
                        }
                    } else if error == nil {
                        HStack(spacing: 10) { ProgressView(); Text("Reading…").foregroundStyle(.secondary) }
                    }
                    if working { HStack(spacing: 10) { ProgressView(); Text("Saving the message…").foregroundStyle(.secondary) } }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .listRowBackground(Dusk.panel)
            }
            .duskList()
            .disabled(working)
            .navigationTitle("Message")             // (all of it doesn't fit between the buttons)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(text: clean, contact: contactAddress) }
                        .disabled(working || was == nil || contactAddress == nil || clean.count > PageNotice.longest)
                }
            }
        }
        .interactiveDismissDisabled(working)
        .task {
            guard was == nil else { return }       // (what's being typed stays)
            do { let n = try await read(); text = n.text; contact = n.contact; was = n; error = nil }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func read() async throws -> PageNotice { PageNotice.parse(try await store.newTool(server, "vpn-sub", "notice", timeout: 30)) }

    /// Only what changed: a message saved again would count as new, from today. `contact` nil: it stays.
    private func save(text: String, contact: String?) {
        working = true; error = nil
        store.change {
            defer { working = false }
            do {
                if let was, text != was.text || (days > 0 && !text.isEmpty) {
                    if text.isEmpty { _ = try await store.newTool(server, "vpn-sub", "notice", "clear", timeout: 90) }
                    // (the text goes in as input: a command line can be read by others on the server)
                    else { _ = try await store.newTool(server, "vpn-sub", "notice", "set" + (days > 0 ? " --days \(days)" : ""), stdin: Data(text.utf8), timeout: 90) }
                    self.was?.text = text; days = 0
                }
                if let contact, let was, contact != was.contact {
                    _ = try await store.newTool(server, "vpn-sub", "contact", contact.isEmpty ? "clear" : shellQuoted(contact), timeout: 90)
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
                guard answerLost(error) else { return }
                // it may be saved all the same
                await store.waitForTools(server, seconds: 60)
                guard let now = try? await read() else { return }
                let longer = days == 0 || text.isEmpty || now.until != was?.until
                was = now
                if now.text == text, longer, contact == nil || now.contact == contact { dismiss() }
            }
        }
    }
}
