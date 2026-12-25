import Contacts
import Foundation
import Observation
import SwiftUI
import VoipMsCore

@Observable
final class AppModel {
    enum Screen: Equatable {
        case loading, signedOut, ready
        case failed(String)
    }

    enum Folder: String, CaseIterable, Identifiable {
        case inbox = "Messages"
        case archived = "Archived"
        var id: String { rawValue }
    }

    // MARK: - State for the views

    private(set) var screen = Screen.loading
    private(set) var conversations: [Conversation] = []
    private(set) var hasLoadedConversations = false
    /// Unread messages for each of the shown numbers.
    private(set) var unreadCounts: [String: Int] = [:]
    private(set) var messages: [Message] = []
    private(set) var hasOlderMessages = false
    private(set) var contacts: ContactDirectory
    private(set) var isSyncing = false
    /// 0 to 1 while the history is being downloaded.
    private(set) var historyProgress: Double?
    /// Why the last sync failed. Shown under the list rather than as an alert, since it's tried again.
    private(set) var syncError: String?
    /// Why messages couldn't be sent, by message.
    private(set) var sendErrors: [Int64: String] = [:]
    var alert: String?

    var selection: ConversationID? {
        didSet {
            guard selection != oldValue else { return }
            messages = []
            hasOlderMessages = false
            messageLimit = Self.pageSize
            let selection = selection
            Task {
                await saveDrafts()
                await reload()
                if let selection, services.usesSystem { await Notifications.remove(selection) }
            }
        }
    }
    var folder = Folder.inbox { didSet { if folder != oldValue { Task { await reload() } } } }
    var searchText = "" { didSet { if searchText != oldValue { Task { await reload() } } } }
    /// Shows only this number's conversations. Nil shows those of all numbers, newest first.
    var onlyDID: String? { didSet { if onlyDID != oldValue { Task { await reload() } } } }

    var settings: AccountSettings {
        didSet {
            guard settings != oldValue, let data = try? JSONEncoder().encode(settings) else { return }
            services.defaults.set(data, forKey: "account")
        }
    }
    var notificationsEnabled: Bool { didSet { services.defaults.set(notificationsEnabled, forKey: "notifications") } }
    var backgroundRefreshEnabled: Bool { didSet { services.defaults.set(backgroundRefreshEnabled, forKey: "backgroundRefresh") } }
    /// The server that has a picture can see when it's downloaded.
    var loadsPictures: Bool { didSet { services.defaults.set(loadsPictures, forKey: "loadsPictures") } }

    // MARK: - Private

    private static let pageSize = 100
    /// How often to check while the app is open. VoIP.ms has a limit per minute.
    private static let pollInterval = Duration.seconds(20)

    let services: AppServices
    @ObservationIgnored private(set) var store: MessageStore?
    @ObservationIgnored private var credentials: Credentials?
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var hasAskedForPermissions = false
    @ObservationIgnored private var messageLimit = pageSize
    @ObservationIgnored private var reloadCount = 0
    /// How many messages the last sync added.
    @ObservationIgnored private var lastAdded = 0
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Bool, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var draftTask: Task<Void, Never>?
    @ObservationIgnored private var unsavedDrafts: [ConversationID: String] = [:]
    @ObservationIgnored private let backgroundTime = BackgroundTime()

    init(services: AppServices) {
        self.services = services
        let defaults = services.defaults
        defaults.register(defaults: ["notifications": true, "backgroundRefresh": true, "loadsPictures": true])
        settings = defaults.data(forKey: "account").flatMap { try? JSONDecoder().decode(AccountSettings.self, from: $0) } ?? AccountSettings()
        notificationsEnabled = defaults.bool(forKey: "notifications")
        backgroundRefreshEnabled = defaults.bool(forKey: "backgroundRefresh")
        loadsPictures = defaults.bool(forKey: "loadsPictures")
        contacts = services.contacts
    }

    var email: String { credentials?.email ?? "" }
    private var api: VoipMsAPI? { credentials.map { VoipMsAPI(credentials: $0, transport: services.transport) } }

    func number(_ did: String) -> NumberSettings? { settings.numbers.first { $0.did == did } }

    /// The number being looked at, or else the one used last.
    var numberForNewMessages: String? {
        let shown = settings.shownNumbers.map(\.did)
        return [onlyDID, selection?.did, settings.lastUsedDID].compactMap(\.self).first(where: shown.contains) ?? shown.first
    }

    // MARK: - Starting and stopping

    /// Opens the database and reads the sign-in. iOS can open the app while a background check is starting it,
    /// so this may be called twice at the same time.
    func start() async {
        let task = startTask ?? Task {
            defer { startTask = nil }
            await performStart()
        }
        startTask = task
        await task.value
    }

    private func performStart() async {
        switch screen {
        case .loading, .failed: break
        case .signedOut, .ready: return
        }
        do {
            if store == nil {
                await services.prepare?(self)
                let store = try MessageStore(url: services.databaseURL)
                try await store.markAllSendingAsNotSent()
                self.store = store
            }
            credentials = try services.loadCredentials()
        } catch let error as KeychainError {
            // iOS started the app before the iPad was unlocked. Tried again when it's opened.
            Log.error(error.localizedDescription)
            if isActive { screen = .failed(error.localizedDescription) }
            return
        } catch {
            Log.error("Couldn't open the database: \(error.localizedDescription)")
            screen = .failed(error.localizedDescription)
            return
        }
        guard credentials != nil else {
            screen = .signedOut
            return
        }
        if services.usesSystem { contacts = await ContactDirectory.load() }
        await reload()
        screen = .ready
    }

    func scenePhaseChanged(to phase: ScenePhase) async {
        switch phase {
        case .active:
            isActive = true
            backgroundTime.end()
            await start()
            // The app may have gone to the background again in the meantime.
            guard screen == .ready, isActive else { return }
            startPolling()
            await askForPermissions()
        case .background:
            isActive = false
            // Keeps sending and checking for a little while, until iOS suspends the app.
            backgroundTime.begin { [weak self] in self?.stopPolling() }
            let polling = pollTask
            Task {
                await saveDrafts()
                Log.save()
                try? await Task.sleep(for: .seconds(25))
                guard !isActive, pollTask == polling else { return }
                stopPolling()
                backgroundTime.end()
            }
        default: break
        }
    }

    private func askForPermissions() async {
        guard services.usesSystem, !hasAskedForPermissions else { return }
        hasAskedForPermissions = true
        if ContactDirectory.needsPermission {
            await ContactDirectory.requestPermission()
            await reloadContacts()
        }
        if notificationsEnabled { await Notifications.requestPermission() }
    }

    func reloadContacts() async {
        guard services.usesSystem else { return }
        contacts = await ContactDirectory.load()
        await reload()
    }

    // MARK: - Account

    func signIn(email: String, password: String) async throws {
        let credentials = Credentials(
            email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: password.trimmingCharacters(in: .newlines)
        )
        let numbers = try await VoipMsAPI(credentials: credentials, transport: services.transport).numbers()
        try services.saveCredentials(credentials)
        self.credentials = credentials
        settings = AccountSettings()
        settings.update(with: numbers)
        Log.info("Signed in; \(settings.numbers.count) of \(numbers.count) numbers can text")
        await reload()
        screen = .ready
        startPolling()
        await askForPermissions()
    }

    /// Also deletes the messages on this device. VoIP.ms keeps its copies.
    func signOut() async {
        stopPolling()
        cancelSync()
        _ = await syncTask?.value
        await sendTask?.value
        do {
            try services.saveCredentials(nil)
            try await store?.deleteAll()
        } catch {
            alert = error.localizedDescription
            return
        }
        credentials = nil
        unsavedDrafts = [:]
        sendErrors = [:]
        services.media.deleteAll()
        settings = AccountSettings()
        selection = nil
        onlyDID = nil
        syncError = nil
        await reload()
        if services.usesSystem {
            Notifications.removeAll()
            Notifications.setBadge(0)
        }
        screen = .signedOut
    }

    /// Looks for numbers that were added or removed at VoIP.ms.
    func refreshNumbers() async {
        guard let api else { return }
        do {
            let numbers = try await api.numbers()
            let before = settings.downloadedDIDs
            settings.update(with: numbers)
            if !settings.downloadedDIDs.isSubset(of: before) { settings.hasHistory = false }
            await reload()
        } catch {
            alert = error.localizedDescription
        }
    }

    func update(_ number: NumberSettings) {
        guard let index = settings.numbers.firstIndex(where: { $0.did == number.did }) else { return }
        // Its older messages aren't here yet.
        if number.downloadsMessages, !settings.numbers[index].downloadsMessages { settings.hasHistory = false }
        settings.numbers[index] = number
        if !number.showsConversations, onlyDID == number.did { onlyDID = nil }
        Task { await reload() }
    }

    // MARK: - Reading

    /// Brings what's on the screen in line with the database.
    func reload() async {
        guard let store else { return }
        reloadCount += 1
        let count = reloadCount
        let shown = Set(settings.shownNumbers.map(\.did))
        let selection = selection
        let limit = messageLimit
        do {
            if let selection, isActive { try await store.markRead(selection) }
            let conversations = try await store.conversations(
                dids: onlyDID.map { [$0] } ?? shown, archived: folder == .archived, matching: searchText, contactNames: contacts.names
            )
            var messages = if let selection { try await store.messages(in: selection, limit: limit + 1) } else { [Message]() }
            var unread: [String: Int] = [:]
            for did in shown { unread[did] = try await store.unreadCount(dids: [did]) }
            // Something changed while this was loading, and a newer reload is on its way.
            guard count == reloadCount else { return }

            let hasOlder = messages.count > limit
            if hasOlder { messages.removeFirst() }
            if self.conversations != conversations { self.conversations = conversations }
            if unreadCounts != unread { unreadCounts = unread }
            if self.messages != messages { self.messages = messages }
            if hasOlderMessages != hasOlder { hasOlderMessages = hasOlder }
            hasLoadedConversations = true
            if services.usesSystem { Notifications.setBadge(unread.values.reduce(0, +)) }
        } catch {
            Log.error("Couldn't read messages: \(error.localizedDescription)")
            alert = error.localizedDescription
        }
    }

    func loadOlderMessages() async {
        messageLimit += Self.pageSize
        await reload()
    }

    func open(_ id: ConversationID) {
        searchText = ""
        folder = .inbox
        if onlyDID != nil, onlyDID != id.did { onlyDID = nil }
        selection = id
    }

    // MARK: - Syncing

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task {
            var pause = Self.pollInterval
            while !Task.isCancelled {
                let succeeded = await sync()
                pause = succeeded ? Self.pollInterval : min(pause * 2, .seconds(300))
                try? await Task.sleep(for: pause)
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    func cancelSync() { syncTask?.cancel() }

    /// Downloads new messages, or with `everything`, all of them since the start date.
    @discardableResult
    func sync(everything: Bool = false) async -> Bool {
        while let running = syncTask {
            let succeeded = await running.value
            if !everything { return succeeded }
        }
        let task = Task {
            defer { syncTask = nil }
            return await performSync(everything: everything)
        }
        syncTask = task
        return await task.value
    }

    private func performSync(everything: Bool) async -> Bool {
        guard let api, let store else { return false }
        let dids = settings.downloadedDIDs
        guard !dids.isEmpty else { return true }
        let isFirst = !settings.hasHistory
        let startedAt = Date.now
        isSyncing = true
        if isFirst || everything { historyProgress = 0 }
        defer {
            isSyncing = false
            historyProgress = nil
        }
        do {
            let added = try await Synchronizer(api: api, store: store).sync(
                isFirst || everything ? .full(restoreDeleted: everything && settings.restoresDeleted) : .recent(since: settings.lastSync),
                dids: dids, startDate: settings.startDate,
                markUnread: !isFirst && !everything
            ) { [weak self] progress in
                await self?.showProgress(progress)
            }
            // Numbers can change in the settings while this runs. Then the next sync starts over.
            if settings.downloadedDIDs.isSubset(of: dids) {
                settings.hasHistory = true
                settings.lastSync = startedAt
            }
            syncError = nil
            lastAdded = added.count
            if !added.isEmpty || isFirst { Log.info("Sync added \(added.count) messages") }
            await reload()
            if !isFirst, !everything { await notify(about: added) }
            return true
        } catch is CancellationError {
            return false
        } catch {
            Log.error("Sync failed: \(error.localizedDescription)")
            syncError = error.localizedDescription
            return false
        }
    }

    private func showProgress(_ progress: Double) {
        if historyProgress != nil { historyProgress = progress }
    }

    private func notify(about added: [Message]) async {
        guard notificationsEnabled, services.usesSystem else { return }
        let new = added.filter { message in
            message.isIncoming && number(message.conversationID.did)?.notifies == true
                && !(isActive && selection == message.conversationID)
        }
        for message in new.suffix(20) {
            await Notifications.post(
                message,
                title: contacts.title(for: message.conversationID.contact),
                subtitle: settings.shownNumbers.count > 1 ? "To \(number(message.conversationID.did)?.fullTitle ?? "")" : nil
            )
        }
    }

    /// Called when iOS wakes the app to check for messages. Returns whether it worked.
    func checkInBackground(_ trigger: BackgroundCheck.Trigger) async -> Bool {
        let date = Date.now
        await start()
        guard screen != .signedOut else { return true }
        var problem: String?
        lastAdded = 0
        if screen != .ready {
            problem = "The iPad hasn't been unlocked since it started"
        } else if await !sync() {
            problem = syncError ?? "Ran out of time"
        }
        let check = BackgroundCheck(
            date: date, trigger: trigger, seconds: Date.now.timeIntervalSince(date), newMessages: lastAdded, problem: problem
        )
        settings.backgroundChecks = Array(([check] + settings.backgroundChecks).prefix(20))
        Log.info("Background check (\(trigger.rawValue)) took \(String(format: "%.1f", check.seconds)) s, \(check.newMessages) new, \(problem ?? "OK")")
        Log.save()
        return problem == nil
    }

    // MARK: - Sending

    /// Returns false if the message can't be sent like this, and says why.
    func send(_ text: String, pictures: [OutgoingPicture] = [], to id: ConversationID) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let store, !text.isEmpty || !pictures.isEmpty else { return false }
        if !pictures.isEmpty, text.utf8.count > MessageText.maxMMSBytes {
            alert = "That's too long to send with a picture. Send the text on its own."
            return false
        }
        setDraft("", for: id)
        inSendingOrder {
            do {
                let links = try pictures.map(self.services.media.saveSent)
                let messages = try await store.insertOutgoing(links.isEmpty ? MessageText.split(text) : [text], media: links, to: id)
                try await store.setArchived(false, id)
                await self.reload()
                for message in messages { await self.deliver(message) }
            } catch {
                self.alert = "The message wasn't saved: \(error.localizedDescription)"
            }
        }
        return true
    }

    func sendAgain(_ message: Message) {
        guard let store, message.status == .notSent else { return }
        inSendingOrder {
            // It may have gone through after all, if the connection dropped before VoIP.ms answered. The sync
            // recognizes it then.
            await self.sync()
            guard let current = try? await store.message(id: message.id), current.status == .notSent else { return }
            try? await store.markSending(message.id)
            await self.reload()
            await self.deliver(message)
        }
    }

    /// One at a time, so that messages arrive in the order they were written.
    private func inSendingOrder(_ work: @escaping () async -> Void) {
        let previous = sendTask
        sendTask = Task {
            await previous?.value
            await work()
        }
    }

    private func deliver(_ message: Message) async {
        guard let store else { return }
        sendErrors[message.id] = nil
        do {
            guard let api else { throw VoipMsError.api("missing_credentials") }
            let voipID: Int64
            if message.media.isEmpty {
                voipID = try await api.sendSMS(message.text, to: message.conversationID)
            } else {
                let files = try message.media.compactMap(services.media.sentFile).map { file in
                    (data: try Data(contentsOf: file), mimeType: file.pathExtension == "gif" ? "image/gif" : "image/jpeg")
                }
                voipID = try await api.sendMMS(message.text, media: files, to: message.conversationID)
            }
            try await store.markSent(message.id, voipID: voipID)
        } catch {
            Log.error("Sending failed: \(error.localizedDescription)")
            sendErrors[message.id] = error.localizedDescription
            try? await store.markNotSent(message.id)
            if case VoipMsError.interrupted = error { await sync() }
        }
        await reload()
    }

    // MARK: - Drafts

    func draft(for id: ConversationID) async -> String {
        if let unsaved = unsavedDrafts[id] { return unsaved }
        return (try? await store?.draft(for: id)) ?? ""
    }

    func setDraft(_ text: String, for id: ConversationID) {
        unsavedDrafts[id] = text
        guard draftTask == nil else { return }
        draftTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            draftTask = nil
            await saveDrafts()
        }
    }

    private func saveDrafts() async {
        while let (id, text) = unsavedDrafts.first {
            try? await store?.setDraft(text, for: id)
            // Typing may have gone on in the meantime.
            if unsavedDrafts[id] == text { unsavedDrafts[id] = nil }
        }
    }

    // MARK: - Conversations

    private func change(_ work: (MessageStore) async throws -> Void) async {
        guard let store else { return }
        do {
            try await work(store)
        } catch {
            alert = error.localizedDescription
        }
        await reload()
    }

    func setArchived(_ archived: Bool, _ id: ConversationID) async {
        if archived, selection == id { selection = nil }
        await change { try await $0.setArchived(archived, id) }
    }

    func markRead(_ id: ConversationID) async { await change { try await $0.markRead(id) } }

    func markUnread(_ id: ConversationID) async {
        // An open conversation is always read.
        if selection == id { selection = nil }
        await change { try await $0.markUnread(id) }
    }

    func delete(_ message: Message) async {
        sendErrors[message.id] = nil
        await change { try await $0.deleteMessage(message.id) }
    }

    func deleteConversation(_ id: ConversationID) async {
        unsavedDrafts[id] = nil
        if selection == id { selection = nil }
        await change { try await $0.deleteConversation(id) }
    }

    // MARK: - Database

    /// Writes the messages to a file, for a backup or for the Android app.
    func exportDatabase() async -> URL? {
        guard let store else { return nil }
        let file = URL.temporaryDirectory.appendingPathComponent("sms.db")
        do {
            try await store.export(to: file)
            return file
        } catch {
            alert = "The export failed: \(error.localizedDescription)"
            return nil
        }
    }

    func importDatabase(from file: URL) async {
        let hasAccess = file.startAccessingSecurityScopedResource()
        defer { if hasAccess { file.stopAccessingSecurityScopedResource() } }
        await change { try await $0.importDatabase(from: file) }
        // Whatever came in since the export is still missing.
        settings.hasHistory = false
        await sync()
    }

    /// Removes the messages of numbers that aren't on the account any more.
    func cleanUpDatabase() async {
        let dids = Set(settings.numbers.map(\.did))
        await change { try await $0.deleteAll(exceptDIDs: dids) }
    }

    func deleteAllMessages() async {
        cancelSync()
        _ = await syncTask?.value
        selection = nil
        services.media.deleteAll()
        await change { try await $0.deleteAll() }
        settings.hasHistory = false
    }
}
