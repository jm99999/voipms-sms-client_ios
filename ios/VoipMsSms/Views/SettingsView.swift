import SwiftUI
import UniformTypeIdentifiers
import VoipMsCore

struct SettingsView: View {
    private enum Confirmation: String, Identifiable {
        case signOut, deleteAll, importing
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmation: Confirmation?
    @State private var isPickingImport = false
    @State private var isExporting = false
    @State private var exportFile: URL?
    @State private var notificationsAreDenied = false
    @State private var isRefreshingNumbers = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section("Account") {
                    LabeledContent("Signed in as", value: model.email)
                    Button("Sign Out…", role: .destructive) { confirmation = .signOut }
                }

                Section("Phone Numbers") {
                    ForEach(model.settings.numbers) { number in
                        NavigationLink {
                            NumberSettingsView(did: number.did)
                        } label: {
                            LabeledContent(number.title, value: number.detail)
                        }
                    }
                    Button("Update from VoIP.ms") {
                        isRefreshingNumbers = true
                        Task {
                            await model.refreshNumbers()
                            isRefreshingNumbers = false
                        }
                    }
                    .disabled(isRefreshingNumbers)
                }

                Section {
                    DatePicker("Messages since", selection: $model.settings.startDate, in: ...Date.now, displayedComponents: .date)
                    Toggle("Bring back deleted messages", isOn: $model.settings.restoresDeleted)
                    Button("Download Everything Again") { Task { await model.sync(everything: true) } }
                        .disabled(model.isSyncing)
                    LabeledContent("Last check", value: model.settings.lastSync?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
                } header: {
                    Text("Sync")
                } footer: {
                    Text("New messages are downloaded by themselves. After choosing an earlier date, or to bring back messages you deleted here, download everything again.")
                }

                notifications

                Section {
                    Toggle("Load pictures automatically", isOn: $model.loadsPictures)
                } header: {
                    Text("Pictures")
                }

                Section {
                    Button("Export Messages…") {
                        Task {
                            exportFile = await model.exportDatabase()
                            isExporting = exportFile != nil
                        }
                    }
                    Button("Import Messages…") { confirmation = .importing }
                    Button("Remove Messages of Old Numbers") { Task { await model.cleanUpDatabase() } }
                    Button("Delete All Messages…", role: .destructive) { confirmation = .deleteAll }
                } header: {
                    Text("Database")
                } footer: {
                    Text("Exports are compatible with the VoIP.ms SMS app for Android, in both directions. The file isn't encrypted.")
                }

                Section("About") {
                    NavigationLink("Log") { LogView() }
                    Link("VoIP.ms API Settings", destination: URL(string: "https://voip.ms/m/api.php")!)
                    Text("Based on VoIP.ms SMS for Android by Michael Kourlas (Apache License 2.0) and SwiftGMessages by Max Weinbach (MIT License). Not affiliated with VoIP.ms.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .modifier(ModelAlert())
        .task { notificationsAreDenied = await Notifications.isDenied() }
        .fileMover(isPresented: $isExporting, file: exportFile) { result in
            if case .failure(let error) = result { model.alert = "The export failed: \(error.localizedDescription)" }
        }
        .fileImporter(isPresented: $isPickingImport, allowedContentTypes: [.data]) { result in
            switch result {
            case .success(let file): Task { await model.importDatabase(from: file) }
            case .failure(let error): model.alert = "The import failed: \(error.localizedDescription)"
            }
        }
        .alert(item: $confirmation, content: alert)
    }

    private var notifications: some View {
        @Bindable var model = model
        return Section {
            Toggle("Notifications", isOn: $model.notificationsEnabled)
            if model.notificationsEnabled, notificationsAreDenied {
                Link("Allow in the Settings app", destination: URL(string: UIApplication.openNotificationSettingsURLString)!)
            }
            Toggle("Check in the background", isOn: $model.backgroundRefreshEnabled)
                .onChange(of: model.backgroundRefreshEnabled) { _, enabled in BackgroundRefresh.schedule(enabled: enabled) }
            Button("Run a Background Check Now") { Task { _ = await model.checkInBackground(.manual) } }
                .disabled(model.isSyncing)
            if !model.settings.backgroundChecks.isEmpty {
                DisclosureGroup("Recent checks") {
                    ForEach(model.settings.backgroundChecks) { check in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(check.date.formatted(date: .abbreviated, time: .shortened)) · \(Self.name(check.trigger))")
                            Text(check.problem ?? "OK, \(check.newMessages) new, \(check.seconds.formatted(.number.precision(.fractionLength(1)))) s")
                                .font(.footnote)
                                .foregroundStyle(check.problem == nil ? Color.secondary : .red)
                        }
                    }
                }
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Texts arrive within about 20 seconds while the app is open. In the background iOS decides when the app may check, from every 15 minutes to every few hours. If you close the app in the app switcher, it doesn't check until you open it again.")
        }
    }

    private static func name(_ trigger: BackgroundCheck.Trigger) -> String {
        switch trigger {
        case .refresh: "woken by iOS"
        case .processing: "woken by iOS while idle"
        case .manual: "by hand"
        }
    }

    private func alert(for confirmation: Confirmation) -> Alert {
        switch confirmation {
        case .signOut:
            Alert(
                title: Text("Sign out?"), message: Text("The messages on this device are deleted. VoIP.ms keeps its copies."),
                primaryButton: .destructive(Text("Sign Out")) {
                    dismiss()
                    Task { await model.signOut() }
                }, secondaryButton: .cancel()
            )
        case .deleteAll:
            Alert(
                title: Text("Delete all messages?"),
                message: Text("They're deleted on this device. The ones since the start date are downloaded from VoIP.ms again."),
                primaryButton: .destructive(Text("Delete")) { Task { await model.deleteAllMessages() } }, secondaryButton: .cancel()
            )
        case .importing:
            Alert(
                title: Text("Replace the messages on this device?"),
                message: Text("Choose a file that was exported here or by the Android app. It replaces the messages that are here now."),
                primaryButton: .default(Text("Choose File")) { isPickingImport = true }, secondaryButton: .cancel()
            )
        }
    }
}

private struct NumberSettingsView: View {
    @Environment(AppModel.self) private var model
    let did: String

    var body: some View {
        Form {
            if let number = model.number(did) {
                Section {
                    TextField("Name, such as Home or Work", text: binding(number, \.label))
                        .autocorrectionDisabled()
                } header: {
                    Text("Name")
                } footer: {
                    Text("Shown with its conversations and notifications. Only on this device.")
                }
                Section {
                    Toggle("Download messages", isOn: binding(number, \.downloadsMessages))
                    Toggle("Show conversations", isOn: binding(number, \.showsConversations))
                    Toggle("Notifications", isOn: binding(number, \.notifies))
                } header: {
                    Text([PhoneNumber.formatted(did), number.place].filter { !$0.isEmpty }.joined(separator: " · "))
                }
            }
        }
        .navigationTitle(model.number(did)?.title ?? "")
    }

    private func binding<Value>(_ number: NumberSettings, _ key: WritableKeyPath<NumberSettings, Value>) -> Binding<Value> {
        Binding { number[keyPath: key] } set: { value in
            var number = number
            number[keyPath: key] = value
            model.update(number)
        }
    }
}

private struct LogView: View {
    private let text = Log.lines.joined(separator: "\n")

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "Nothing yet" : text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Log")
        .toolbar { ShareLink(item: text) }
        .safeAreaInset(edge: .bottom) {
            Text("Times and errors only: no messages, names or phone numbers.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(8)
        }
    }
}
