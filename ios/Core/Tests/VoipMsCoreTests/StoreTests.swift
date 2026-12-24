import Foundation
import Testing
@testable import VoipMsCore

let me = "6145550100"
let alex = ConversationID(did: me, contact: "6145550111")
let maya = ConversationID(did: me, contact: "6145550122")

func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_790_000_000 + seconds) }

func server(
    _ voipID: Int64, _ text: String, from id: ConversationID = alex, incoming: Bool = true, at seconds: TimeInterval = 0, media: [String] = []
) -> ServerMessage {
    ServerMessage(voipID: voipID, date: date(seconds), isIncoming: incoming, conversationID: id, text: text, media: media)
}

func temporaryFile() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("voipms-\(UUID().uuidString).db")
}

func makeStore() throws -> MessageStore { try MessageStore(url: temporaryFile()) }

@Suite struct StoreTests {
    @Test func insertsEachMessageOnce() async throws {
        let store = try makeStore()
        #expect(try await store.insert([server(1, "Hi"), server(2, "There", at: 5)]).count == 2)
        #expect(try await store.insert([server(1, "Hi"), server(2, "There", at: 5), server(3, "New", at: 9)]).map(\.text) == ["New"])
        #expect(try await store.messages(in: alex, limit: 10).map(\.text) == ["Hi", "There", "New"])
        #expect(try await store.messages(in: alex, limit: 2).map(\.text) == ["There", "New"])
        #expect(try await store.unreadCount(dids: [me]) == 3)
    }

    @Test func keepsAnMMSWithTheSameIDAsAnSMS() async throws {
        let store = try makeStore()
        _ = try await store.insert([server(7, "SMS"), server(7, "MMS", from: maya)])
        #expect(try await store.conversations(dids: [me]).count == 2)
    }

    @Test func deletedMessagesStayDeletedUnlessRestored() async throws {
        let store = try makeStore()
        let added = try await store.insert([server(1, "Hi"), server(2, "There", at: 5)])
        try await store.deleteMessage(added[0].id)
        #expect(try await store.insert([server(1, "Hi")]).isEmpty)
        try await store.deleteConversation(alex)
        #expect(try await store.insert([server(1, "Hi"), server(2, "There")]).isEmpty)
        #expect(try await store.insert([server(1, "Hi")], restoreDeleted: true).count == 1)
        #expect(try await store.insert([server(1, "Hi")]).isEmpty)
    }

    @Test func sendingGoesThroughItsStates() async throws {
        let store = try makeStore()
        let sent = try await store.insertOutgoing(["one", "two"], to: alex, date: date(0))
        #expect(sent.map(\.status) == [.sending, .sending])
        try await store.markSent(sent[0].id, voipID: 50, date: date(1))
        try await store.markAllSendingAsNotSent()
        #expect(try await store.message(id: sent[0].id)?.status == .sent)
        #expect(try await store.message(id: sent[1].id)?.status == .notSent)
        // The server's copy of the first one isn't added again.
        #expect(try await store.insert([server(50, "one", incoming: false)]).isEmpty)
    }

    @Test func recognizesAMessageThatWentThroughAfterAll() async throws {
        let store = try makeStore()
        let sent = try await store.insertOutgoing(["On my way"], to: alex, date: date(0))
        try await store.markNotSent(sent[0].id)
        #expect(try await store.insert([server(51, "On my way", incoming: false, at: 20)]).isEmpty)
        let messages = try await store.messages(in: alex, limit: 10)
        #expect(messages.count == 1)
        #expect(messages[0].status == .sent && messages[0].voipID == 51)
        // The same text much later is a new message.
        #expect(try await store.insert([server(52, "On my way", incoming: false, at: 90_000)]).count == 1)
    }

    @Test func syncDuringSendingLeavesOneCopy() async throws {
        let store = try makeStore()
        let sent = try await store.insertOutgoing(["Hello  there"], to: alex, date: date(0))
        // VoIP.ms changed the text a little, so the sync can't tell it's the same message.
        #expect(try await store.insert([server(60, "Hello there", incoming: false, at: 1)]).count == 1)
        try await store.markSent(sent[0].id, voipID: 60, date: date(2))
        #expect(try await store.messages(in: alex, limit: 10).map(\.id) == [sent[0].id])
    }

    @Test func listsAndSearchesConversations() async throws {
        let store = try makeStore()
        _ = try await store.insert([
            server(1, "Dinner at 100% Pasta?", at: 0), server(2, "Sure", at: 10), server(3, "See you", from: maya, at: 5),
        ])
        try await store.markRead(maya)
        var list = try await store.conversations(dids: [me])
        #expect(list.map(\.id) == [alex, maya])
        #expect(list.map(\.unreadCount) == [2, 0])
        #expect(list[0].message?.text == "Sure")

        list = try await store.conversations(dids: [me], matching: "PASTA")
        #expect(list.map { $0.message?.text } == ["Dinner at 100% Pasta?"])
        #expect(try await store.conversations(dids: [me], matching: "0% p").count == 1)
        #expect(try await store.conversations(dids: [me], matching: "%%").isEmpty)
        #expect(try await store.conversations(dids: [me], matching: "555-0122").map(\.id) == [maya])
        #expect(try await store.conversations(dids: [me], matching: "may", contactNames: [maya.contact: "Maya"]).map(\.id) == [maya])
        #expect(try await store.conversations(dids: ["9999999999"]).isEmpty)
        #expect(try await store.conversations(dids: []).isEmpty)
    }

    @Test func draftsShowUpAndGoAway() async throws {
        let store = try makeStore()
        _ = try await store.insert([server(1, "Hi")])
        try await store.setDraft("Half a", for: alex)
        try await store.setDraft("Half a thought", for: alex)
        try await store.setDraft("New person", for: maya)
        let list = try await store.conversations(dids: [me])
        #expect(list.map(\.id) == [maya, alex])
        #expect(list[0].message == nil)
        #expect(list[1].draft == "Half a thought")
        #expect(try await store.draft(for: alex) == "Half a thought")
        try await store.setDraft("", for: maya)
        #expect(try await store.conversations(dids: [me]).map(\.id) == [alex])
    }

    @Test func newMessagesBringAConversationBackFromTheArchive() async throws {
        let store = try makeStore()
        _ = try await store.insert([server(1, "Hi")])
        try await store.setArchived(true, alex)
        #expect(try await store.conversations(dids: [me]).isEmpty)
        #expect(try await store.conversations(dids: [me], archived: true).map(\.id) == [alex])
        _ = try await store.insert([server(1, "Hi")])
        #expect(try await store.conversations(dids: [me], archived: true).count == 1)
        _ = try await store.insert([server(2, "Back", at: 5)])
        #expect(try await store.conversations(dids: [me]).map(\.id) == [alex])
    }

    @Test func markingUnreadMarksTheNewestReceivedMessage() async throws {
        let store = try makeStore()
        _ = try await store.insert([server(1, "Hi"), server(2, "There", at: 5), server(3, "Mine", incoming: false, at: 9)], markUnread: false)
        #expect(try await store.unreadCount(dids: [me]) == 0)
        try await store.markUnread(alex)
        #expect(try await store.messages(in: alex, limit: 9).map(\.isUnread) == [false, true, false])
    }

    @Test func exportsAndImports() async throws {
        let store = try makeStore()
        _ = try await store.insert([server(1, "Hi", media: ["https://voip.ms/a.jpg"])])
        try await store.setArchived(true, alex)
        try await store.setDraft("draft", for: maya)
        let file = temporaryFile()
        try await store.export(to: file)

        // What Android's Room checks before it opens a database.
        let raw = try SQLiteConnection(path: file.path, readOnly: true)
        #expect(try raw.query("PRAGMA user_version") { $0.int(0) } == [11])
        #expect(try raw.query("SELECT identity_hash FROM room_master_table WHERE id = 42") { $0.text(0) } == ["cddedea65b24b844237b4da443fc2181"])

        let other = try makeStore()
        _ = try await other.insert([server(9, "Replaced")])
        try await other.importDatabase(from: file)
        #expect(try await other.messages(in: alex, limit: 9).map(\.media) == [["https://voip.ms/a.jpg"]])
        #expect(try await other.conversations(dids: [me], archived: true).map(\.id) == [alex])
        #expect(try await other.draft(for: maya) == "draft")
        #expect(try await other.insert([server(2, "Works on", at: 5)]).count == 1)
    }

    @Test func refusesABadImportAndKeepsTheMessages() async throws {
        let store = try makeStore()
        _ = try await store.insert([server(1, "Precious")])
        let garbage = temporaryFile()
        try Data(repeating: 0x41, count: 9000).write(to: garbage)
        let wrong = temporaryFile()
        try SQLiteConnection(path: wrong.path).run("PRAGMA user_version = 3")
        let unrelated = temporaryFile()
        try SQLiteConnection(path: unrelated.path).run("PRAGMA user_version = 11")
        for file in [garbage, wrong, unrelated, temporaryFile()] {
            await #expect(throws: (any Error).self) { try await store.importDatabase(from: file) }
        }
        #expect(try await store.messages(in: alex, limit: 9).map(\.text) == ["Precious"])
    }

    @Test func importsAnOlderDatabaseWithoutMedia() async throws {
        let old = temporaryFile()
        let db = try SQLiteConnection(path: old.path)
        try db.run("CREATE TABLE sms (DatabaseId INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, VoipId INTEGER, Date INTEGER NOT NULL, Type INTEGER NOT NULL, Did TEXT NOT NULL, Contact TEXT NOT NULL, Text TEXT NOT NULL, Unread INTEGER NOT NULL, Delivered INTEGER NOT NULL, DeliveryInProgress INTEGER NOT NULL)")
        try db.run("INSERT INTO sms VALUES (1, 5, 1790000000, 1, '\(me)', '\(alex.contact)', 'Old one', 0, 1, 0)")
        try db.run("PRAGMA user_version = 10")
        let store = try makeStore()
        try await store.importDatabase(from: old)
        #expect(try await store.messages(in: alex, limit: 9).map(\.text) == ["Old one"])
    }

    @Test func cleansUpNumbersThatWereRemoved() async throws {
        let store = try makeStore()
        let other = ConversationID(did: "6145550199", contact: alex.contact)
        _ = try await store.insert([server(1, "Keep"), server(2, "Drop", from: other)])
        try await store.deleteAll(exceptDIDs: [me])
        #expect(try await store.conversations(dids: [me, other.did]).map(\.id) == [alex])
        try await store.deleteAll()
        #expect(try await store.conversations(dids: [me]).isEmpty)
    }
}
