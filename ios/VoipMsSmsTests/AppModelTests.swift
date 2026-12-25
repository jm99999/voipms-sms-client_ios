import Foundation
import Testing
import VoipMsCore
@testable import VoipMsSms

/// Answers like VoIP.ms, with whatever the test puts in it.
private actor FakeVoipMs: VoipMsTransport {
    var rows: [String] = []
    var sendAnswers: [Result<String, VoipMsError>] = []
    var syncError: VoipMsError?
    private(set) var sent: [String] = []

    func add(_ id: Int, _ text: String, incoming: Bool = true, did: String = "6145550100", date: Date = .now) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = VoipMsAPI.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        rows.append(#"{"id":"\#(id)","date":"\#(formatter.string(from: date))","type":"\#(incoming ? 1 : 0)","did":"\#(did)","contact":"6145550111","message":"\#(text)"}"#)
    }

    func answerSends(_ answers: Result<String, VoipMsError>...) { sendAnswers = answers }
    func failSyncs(with error: VoipMsError?) { syncError = error }

    func post(_ fields: [(name: String, value: String)]) async throws -> Data {
        let values = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value) })
        switch values["method"] {
        case "getDIDsInfo":
            guard values["api_password"] == "right" else { return Data(#"{"status":"invalid_credentials"}"#.utf8) }
            return Data(#"{"status":"success","dids":[{"did":"6145550100","description":"Home","sms_enabled":"1"},{"did":"6145550101","sms_enabled":"0"}]}"#.utf8)
        case "getMMS":
            if let syncError { throw syncError }
            return Data((rows.isEmpty ? #"{"status":"no_sms"}"# : #"{"status":"success","sms":[\#(rows.joined(separator: ","))]}"#).utf8)
        default:
            sent.append(values["message"] ?? "")
            return Data(try sendAnswers.removeFirst().get().utf8)
        }
    }
}

private let alex = ConversationID(did: "6145550100", contact: "6145550111")

@MainActor
private func makeModel(_ server: FakeVoipMs, signedIn: Bool = true) async -> AppModel {
    let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let model = AppModel(services: AppServices(
        defaults: UserDefaults(suiteName: folder.lastPathComponent)!,
        databaseURL: folder.appendingPathComponent("sms.db"),
        media: MediaStore(sentFolder: folder.appendingPathComponent("Sent"), cacheFolder: folder.appendingPathComponent("Cache")),
        transport: server,
        loadCredentials: { signedIn ? Credentials(email: "a@example.com", password: "right") : nil },
        saveCredentials: { _ in },
        usesSystem: false
    ))
    if signedIn {
        model.settings.numbers = [NumberSettings(did: "6145550100")]
        model.settings.hasHistory = true
    }
    await model.start()
    return model
}

@MainActor
private func wait(until condition: () async -> Bool) async throws {
    for _ in 0..<200 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(25))
    }
    Issue.record("Timed out")
}

@MainActor
@Suite struct AppModelTests {
    @Test func signingInDownloadsTheHistoryAsRead() async throws {
        let server = FakeVoipMs()
        await server.add(1, "From last week", date: .now.addingTimeInterval(-7 * 86_400))
        let model = await makeModel(server, signedIn: false)
        #expect(model.screen == .signedOut)

        await #expect(throws: VoipMsError.api("invalid_credentials")) { try await model.signIn(email: "a@example.com", password: "wrong") }
        #expect(model.screen == .signedOut)

        try await model.signIn(email: " a@example.com ", password: "right")
        #expect(model.screen == .ready)
        #expect(model.settings.numbers.map(\.did) == ["6145550100"])
        try await wait { model.settings.hasHistory }
        try await wait { model.conversations.map(\.unreadCount) == [0] }

        await server.add(2, "Just now")
        await model.sync()
        #expect(model.conversations.map(\.unreadCount) == [1])
        #expect(model.conversations.first?.message?.text == "Just now")

        await model.signOut()
        #expect(model.screen == .signedOut)
        #expect(model.conversations.isEmpty && model.settings.numbers.isEmpty)
    }

    @Test func sendsInOrderAndSplitsLongTexts() async throws {
        let server = FakeVoipMs()
        await server.answerSends(
            .success(#"{"status":"success","sms":1}"#), .success(#"{"status":"success","sms":2}"#), .success(#"{"status":"success","sms":3}"#)
        )
        let model = await makeModel(server)
        model.selection = alex
        let long = String(repeating: "a", count: 170)
        #expect(model.send(long, to: alex))
        #expect(model.send("Second", to: alex))
        #expect(!model.send("  \n", to: alex))
        try await wait { model.messages.count == 3 && model.messages.allSatisfy { $0.status == .sent } }
        #expect(await server.sent.map(\.count) == [160, 10, 6])
    }

    @Test func aRefusedMessageCanBeSentAgain() async throws {
        let server = FakeVoipMs()
        await server.answerSends(.success(#"{"status":"limit_reached"}"#), .success(#"{"status":"success","sms":7}"#))
        let model = await makeModel(server)
        model.selection = alex
        #expect(model.send("Hello", to: alex))
        try await wait { model.messages.first?.status == .notSent }
        let message = try #require(model.messages.first)
        #expect(model.sendErrors[message.id]?.contains("limit") == true)
        model.sendAgain(message)
        try await wait { model.messages.first?.status == .sent }
        #expect(model.sendErrors.isEmpty)
        #expect(await server.sent == ["Hello", "Hello"])
    }

    @Test func aMessageThatArrivedDespiteAnErrorIsNotSentTwice() async throws {
        let server = FakeVoipMs()
        await server.answerSends(.failure(.interrupted("The connection was lost")))
        await server.add(9, "Hello", incoming: false)
        let model = await makeModel(server)
        model.selection = alex
        #expect(model.send("Hello", to: alex))
        try await wait { model.messages.map(\.status) == [.sent] }
        model.sendAgain(try #require(model.messages.first))
        try await Task.sleep(for: .milliseconds(200))
        #expect(await server.sent == ["Hello"])
        #expect(model.messages.count == 1)
    }

    @Test func draftsComeBack() async throws {
        let model = await makeModel(FakeVoipMs())
        model.setDraft("Half a", for: alex)
        model.setDraft("Half a thought", for: alex)
        #expect(await model.draft(for: alex) == "Half a thought")
        try await wait { (try? await model.store?.draft(for: alex)) == "Half a thought" }
    }

    @Test func aFailedSyncIsShownAndClears() async throws {
        let server = FakeVoipMs()
        await server.failSyncs(with: .unreachable("offline"))
        let model = await makeModel(server)
        #expect(await model.sync() == false)
        #expect(model.syncError?.contains("offline") == true)
        await server.failSyncs(with: nil)
        #expect(await model.sync())
        #expect(model.syncError == nil)
    }

    @Test func backgroundChecksAreRecorded() async throws {
        let server = FakeVoipMs()
        await server.add(1, "While you were away")
        let model = await makeModel(server)
        #expect(await model.checkInBackground(.refresh))
        await server.failSyncs(with: .unreachable("offline"))
        #expect(await !model.checkInBackground(.processing))
        #expect(model.settings.backgroundChecks.map(\.trigger) == [.processing, .refresh])
        #expect(model.settings.backgroundChecks.map(\.newMessages) == [0, 1])
        #expect(model.settings.backgroundChecks.map { $0.problem == nil } == [false, true])
        #expect(model.conversations.map(\.unreadCount) == [1])
    }

    @Test func demoHasSomethingToShow() async {
        let model = AppModel(services: Demo.services())
        // Twice at once, like when the app is opened during a background check.
        async let first: Void = model.start()
        async let second: Void = model.start()
        _ = await (first, second)
        #expect(model.conversations.count == 6)
    }
}
