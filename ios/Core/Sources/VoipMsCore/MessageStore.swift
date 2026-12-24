import Foundation

/// The message database, ported from `database/Database.kt` and its DAOs.
///
/// The tables are exactly those of the Android app (Room schema 11), so a database exported there can
/// be imported here, and the other way round.
public actor MessageStore {
    static let schemaVersion: Int64 = 11
    /// The oldest one the Android app can still read. 9 and 10 have the same tables as 11, less the media.
    static let oldestImportableVersion: Int64 = 9
    private static let roomIdentityHash = "cddedea65b24b844237b4da443fc2181"
    private static let columns = "DatabaseId, VoipId, Date, Type, Did, Contact, Text, Unread, Delivered, DeliveryInProgress, Media1, Media2, Media3"
    private static let newestFirst = "DeliveryInProgress DESC, Date DESC, VoipId DESC, DatabaseId DESC"

    private let url: URL
    private var db: SQLiteConnection

    public init(url: URL) throws {
        self.url = url
        db = try Self.open(url)
    }

    private static func open(_ url: URL) throws -> SQLiteConnection {
        let db = try SQLiteConnection(path: url.path)
        let version = try db.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
        guard version <= schemaVersion else {
            throw DatabaseError(message: "This database is from a newer version of the app.")
        }
        guard version != schemaVersion else { return db }
        try db.transaction {
            for sql in [
                "CREATE TABLE IF NOT EXISTS `sms` (`DatabaseId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `VoipId` INTEGER, `Date` INTEGER NOT NULL, `Type` INTEGER NOT NULL, `Did` TEXT NOT NULL, `Contact` TEXT NOT NULL, `Text` TEXT NOT NULL, `Unread` INTEGER NOT NULL, `Delivered` INTEGER NOT NULL, `DeliveryInProgress` INTEGER NOT NULL, `Media1` TEXT NOT NULL DEFAULT '', `Media2` TEXT NOT NULL DEFAULT '', `Media3` TEXT NOT NULL DEFAULT '')",
                "CREATE TABLE IF NOT EXISTS `archived` (`DatabaseId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `Did` TEXT NOT NULL, `Contact` TEXT NOT NULL, `Archived` INTEGER NOT NULL)",
                "CREATE TABLE IF NOT EXISTS `draft` (`DatabaseId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `Did` TEXT NOT NULL, `Contact` TEXT NOT NULL, `Text` TEXT NOT NULL)",
                "CREATE TABLE IF NOT EXISTS `deleted` (`DatabaseId` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `VoipId` INTEGER NOT NULL, `Did` TEXT NOT NULL)",
                "CREATE TABLE IF NOT EXISTS room_master_table (id INTEGER PRIMARY KEY,identity_hash TEXT)",
                "INSERT OR REPLACE INTO room_master_table (id,identity_hash) VALUES(42, '\(roomIdentityHash)')",
            ] {
                try db.run(sql)
            }
            let existing = try db.query("PRAGMA table_info(sms)") { $0.text(1) }
            for column in ["Media1", "Media2", "Media3"] where !existing.contains(column) {
                try db.run("ALTER TABLE sms ADD COLUMN `\(column)` TEXT NOT NULL DEFAULT ''")
            }
            try db.run("PRAGMA user_version = \(schemaVersion)")
        }
        return db
    }

    private static func message(_ row: SQLiteConnection.Row) -> Message {
        let isIncoming = row.int(3) != 0
        let status: Message.Status = if isIncoming { .received }
            else if row.int(9) != 0 { .sending }
            else if row.int(8) != 0 { .sent }
            else { .notSent }
        return Message(
            id: row.int(0),
            voipID: row.isNull(1) ? nil : row.int(1),
            date: Date(timeIntervalSince1970: TimeInterval(row.int(2))),
            isIncoming: isIncoming,
            conversationID: ConversationID(did: row.text(4), contact: row.text(5)),
            text: row.text(6),
            media: (10...12).map { row.text($0) }.filter { !$0.isEmpty },
            isUnread: row.int(7) != 0,
            status: status
        )
    }

    private static func list(_ values: some Collection<String>) -> (sql: String, values: [SQLiteConnection.Value]) {
        ("(" + values.map { _ in "?" }.joined(separator: ",") + ")", values.map { .text($0) })
    }

    // MARK: - Reading

    /// The conversations of these numbers, newest first. With `matching`, only those where a message, a
    /// draft, either phone number or the contact's name contains it.
    public func conversations(
        dids: Set<String>, archived: Bool = false, matching search: String = "", contactNames: [String: String] = [:]
    ) throws -> [Conversation] {
        guard !dids.isEmpty else { return [] }
        let search = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let numbers = Self.list(dids)

        func newest(where condition: String = "1", _ values: [SQLiteConnection.Value] = []) throws -> [ConversationID: Message] {
            let rows = try db.query("""
                SELECT \(Self.columns) FROM (
                    SELECT *, ROW_NUMBER() OVER (PARTITION BY Did, Contact ORDER BY \(Self.newestFirst)) AS Position
                    FROM sms WHERE Did IN \(numbers.sql) AND \(condition)
                ) WHERE Position = 1
                """, numbers.values + values, Self.message)
            return Dictionary(uniqueKeysWithValues: rows.map { ($0.conversationID, $0) })
        }

        func pairs(_ sql: String) throws -> [(ConversationID, SQLiteConnection.Value)] {
            try db.query(sql, numbers.values) {
                (ConversationID(did: $0.text(0), contact: $0.text(1)), .text($0.text(2)))
            }
        }

        var messages = try newest()
        var drafts: [ConversationID: String] = [:]
        for case (let id, .text(let text)) in try pairs("SELECT Did, Contact, Text FROM draft WHERE Did IN \(numbers.sql)") {
            drafts[id] = text
        }
        var unread: [ConversationID: Int] = [:]
        for case (let id, .text(let count)) in try pairs(
            "SELECT Did, Contact, COUNT(*) FROM sms WHERE Unread = 1 AND Type = 1 AND Did IN \(numbers.sql) GROUP BY Did, Contact"
        ) {
            unread[id] = Int(count)
        }
        let archivedIDs = Set(try pairs("SELECT Did, Contact, '' FROM archived WHERE Archived = 1 AND Did IN \(numbers.sql)").map(\.0))

        var ids = Set(messages.keys).union(drafts.keys)
        if !search.isEmpty {
            let pattern = search.reduce(into: "") { $0 += "\\%_".contains($1) ? "\\\($1)" : String($1) }
            let matches = try newest(where: "Text LIKE ? ESCAPE '\\'", [.text("%\(pattern)%")])
            messages.merge(matches) { _, match in match }
            // Only if it could be a phone number: "at 5" shouldn't bring up every number with a 5 in it.
            let digits = search.allSatisfy { $0.isNumber || " +-().".contains($0) } ? PhoneNumber.digits(search) : ""
            ids = ids.filter { id in
                matches[id] != nil
                    || drafts[id]?.localizedCaseInsensitiveContains(search) == true
                    || contactNames[id.contact]?.localizedCaseInsensitiveContains(search) == true
                    || (!digits.isEmpty && (id.contact.contains(digits) || id.did.contains(digits)))
            }
        }

        return ids
            .filter { archivedIDs.contains($0) == archived }
            .map { Conversation(
                id: $0, message: messages[$0], draft: drafts[$0], unreadCount: unread[$0] ?? 0, isArchived: archived
            ) }
            // A conversation that is only a draft goes first, like in the Android app.
            .sorted {
                let dates = ($0.message?.date ?? .distantFuture, $1.message?.date ?? .distantFuture)
                return dates.0 == dates.1 ? ($0.message?.id ?? 0) > ($1.message?.id ?? 0) : dates.0 > dates.1
            }
    }

    /// The newest messages of a conversation, oldest first.
    public func messages(in id: ConversationID, limit: Int) throws -> [Message] {
        try db.query(
            "SELECT \(Self.columns) FROM sms WHERE Did = ? AND Contact = ? ORDER BY \(Self.newestFirst) LIMIT ?",
            [.text(id.did), .text(id.contact), .int(Int64(limit))], Self.message
        ).reversed()
    }

    public func message(id: Int64) throws -> Message? {
        try db.query("SELECT \(Self.columns) FROM sms WHERE DatabaseId = ?", [.int(id)], Self.message).first
    }

    public func newestDate(dids: Set<String>) throws -> Date? {
        guard !dids.isEmpty else { return nil }
        let numbers = Self.list(dids)
        return try db.query("SELECT MAX(Date) FROM sms WHERE VoipId IS NOT NULL AND Did IN \(numbers.sql)", numbers.values) {
            $0.isNull(0) ? nil : Date(timeIntervalSince1970: TimeInterval($0.int(0)))
        }.first ?? nil
    }

    public func unreadCount(dids: Set<String>) throws -> Int {
        guard !dids.isEmpty else { return 0 }
        let numbers = Self.list(dids)
        return try db.query("SELECT COUNT(*) FROM sms WHERE Unread = 1 AND Type = 1 AND Did IN \(numbers.sql)", numbers.values) {
            Int($0.int(0))
        }.first ?? 0
    }

    public func draft(for id: ConversationID) throws -> String {
        try db.query("SELECT Text FROM draft WHERE Did = ? AND Contact = ?", [.text(id.did), .text(id.contact)]) { $0.text(0) }.first ?? ""
    }

    // MARK: - Sending

    /// Adds outgoing messages that are about to be sent.
    public func insertOutgoing(_ texts: [String], media: [String] = [], to id: ConversationID, date: Date = Date()) throws -> [Message] {
        try db.transaction {
            try texts.map { text in
                try insert(
                    voipID: nil, date: date, isIncoming: false, id: id, text: text, media: media,
                    unread: false, delivered: false, inProgress: true
                )
            }
        }
    }

    public func markSending(_ messageID: Int64) throws {
        try db.run("UPDATE sms SET Delivered = 0, DeliveryInProgress = 1 WHERE DatabaseId = ?", [.int(messageID)])
    }

    public func markNotSent(_ messageID: Int64) throws {
        try db.run("UPDATE sms SET Delivered = 0, DeliveryInProgress = 0 WHERE DatabaseId = ?", [.int(messageID)])
    }

    /// For messages that were being sent when the app was closed.
    public func markAllSendingAsNotSent() throws {
        try db.run("UPDATE sms SET Delivered = 0, DeliveryInProgress = 0 WHERE DeliveryInProgress = 1")
    }

    public func markSent(_ messageID: Int64, voipID: Int64, date: Date = Date()) throws {
        try db.transaction {
            // A sync may have brought in the same message while VoIP.ms was still answering.
            try db.run("""
                DELETE FROM sms WHERE VoipId = ? AND DatabaseId != ? AND Type = 0
                AND (Did, Contact) = (SELECT Did, Contact FROM sms WHERE DatabaseId = ?)
                """, [.int(voipID), .int(messageID), .int(messageID)])
            try db.run(
                "UPDATE sms SET VoipId = ?, Delivered = 1, DeliveryInProgress = 0, Date = ? WHERE DatabaseId = ?",
                [.int(voipID), .int(Int64(date.timeIntervalSince1970)), .int(messageID)]
            )
        }
    }

    // MARK: - Receiving

    /// Adds the messages that aren't here yet and returns them.
    ///
    /// - Parameters:
    ///   - restoreDeleted: Also add messages that were deleted here.
    ///   - markUnread: False for the first download, so old texts don't all show up as new.
    public func insert(_ incoming: [ServerMessage], restoreDeleted: Bool = false, markUnread: Bool = true) throws -> [Message] {
        try db.transaction {
            var added: [Message] = []
            for message in incoming {
                let id = message.conversationID
                let key: [SQLiteConnection.Value] = [.text(id.did), .int(message.voipID)]
                if restoreDeleted {
                    try db.run("DELETE FROM deleted WHERE Did = ? AND VoipId = ?", key)
                } else if try !db.query("SELECT 1 FROM deleted WHERE Did = ? AND VoipId = ?", key, { _ in }).isEmpty {
                    continue
                }
                // VoIP.ms numbers its SMS and MMS separately, so the same ID can come up twice. The Android
                // app only compares the ID and would drop the second one; comparing the contact too keeps it.
                guard try db.query(
                    "SELECT 1 FROM sms WHERE Did = ? AND VoipId = ? AND Contact = ?", key + [.text(id.contact)], { _ in }
                ).isEmpty else { continue }
                if !message.isIncoming, try adopt(message) { continue }

                added.append(try insert(
                    voipID: message.voipID, date: message.date, isIncoming: message.isIncoming, id: id, text: message.text,
                    media: message.media, unread: message.isIncoming && markUnread, delivered: true, inProgress: false
                ))
                try db.run("DELETE FROM archived WHERE Did = ? AND Contact = ?", [.text(id.did), .text(id.contact)])
            }
            return added
        }
    }

    /// If the connection drops after VoIP.ms accepted a message, it looks unsent here but turns up in the
    /// next sync. Recognizes it, so it isn't shown twice and nobody sends it again.
    private func adopt(_ message: ServerMessage) throws -> Bool {
        let time = Int64(message.date.timeIntervalSince1970)
        let match = try db.query("""
            SELECT DatabaseId FROM sms WHERE Did = ? AND Contact = ? AND Type = 0 AND VoipId IS NULL AND Text = ?
            AND (Media1 = '') = ? AND Date BETWEEN ? AND ? ORDER BY Date, DatabaseId LIMIT 1
            """, [
                .text(message.conversationID.did), .text(message.conversationID.contact), .text(message.text),
                .int(message.media.isEmpty ? 1 : 0), .int(time - 900), .int(time + 900),
            ]) { $0.int(0) }.first
        guard let match else { return false }
        try db.run(
            "UPDATE sms SET VoipId = ?, Delivered = 1, DeliveryInProgress = 0, Date = ? WHERE DatabaseId = ?",
            [.int(message.voipID), .int(time), .int(match)]
        )
        return true
    }

    private func insert(
        voipID: Int64?, date: Date, isIncoming: Bool, id: ConversationID, text: String, media: [String],
        unread: Bool, delivered: Bool, inProgress: Bool
    ) throws -> Message {
        let media = Array(media.prefix(3))
        let links = media + Array(repeating: "", count: 3 - media.count)
        try db.run("""
            INSERT INTO sms (VoipId, Date, Type, Did, Contact, Text, Unread, Delivered, DeliveryInProgress, Media1, Media2, Media3)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [
                voipID.map { .int($0) } ?? .null, .int(Int64(date.timeIntervalSince1970)), .int(isIncoming ? 1 : 0),
                .text(id.did), .text(id.contact), .text(text), .int(unread ? 1 : 0), .int(delivered ? 1 : 0), .int(inProgress ? 1 : 0),
            ] + links.map { .text($0) })
        guard let message = try message(id: db.lastInsertID) else { throw DatabaseError(message: "The message wasn't saved.") }
        return message
    }

    // MARK: - Conversations

    public func markRead(_ id: ConversationID) throws {
        try db.run("UPDATE sms SET Unread = 0 WHERE Did = ? AND Contact = ? AND Unread = 1", [.text(id.did), .text(id.contact)])
    }

    /// Marks the newest received message as unread.
    public func markUnread(_ id: ConversationID) throws {
        try db.run("""
            UPDATE sms SET Unread = 1 WHERE DatabaseId =
            (SELECT DatabaseId FROM sms WHERE Did = ? AND Contact = ? AND Type = 1 ORDER BY \(Self.newestFirst) LIMIT 1)
            """, [.text(id.did), .text(id.contact)])
    }

    public func setArchived(_ archived: Bool, _ id: ConversationID) throws {
        try db.transaction {
            try db.run("DELETE FROM archived WHERE Did = ? AND Contact = ?", [.text(id.did), .text(id.contact)])
            if archived {
                try db.run("INSERT INTO archived (Did, Contact, Archived) VALUES (?, ?, 1)", [.text(id.did), .text(id.contact)])
            }
        }
    }

    public func setDraft(_ text: String, for id: ConversationID) throws {
        try db.transaction {
            try db.run("DELETE FROM draft WHERE Did = ? AND Contact = ?", [.text(id.did), .text(id.contact)])
            if !text.isEmpty {
                try db.run("INSERT INTO draft (Did, Contact, Text) VALUES (?, ?, ?)", [.text(id.did), .text(id.contact), .text(text)])
            }
        }
    }

    // MARK: - Deleting

    /// Deletes a message here. VoIP.ms keeps its copy; remembering the ID stops the next sync from
    /// bringing it back.
    public func deleteMessage(_ messageID: Int64) throws {
        try db.transaction {
            try db.run("INSERT INTO deleted (VoipId, Did) SELECT VoipId, Did FROM sms WHERE DatabaseId = ? AND VoipId IS NOT NULL", [.int(messageID)])
            try db.run("DELETE FROM sms WHERE DatabaseId = ?", [.int(messageID)])
        }
    }

    public func deleteConversation(_ id: ConversationID) throws {
        let key: [SQLiteConnection.Value] = [.text(id.did), .text(id.contact)]
        try db.transaction {
            try db.run("INSERT INTO deleted (VoipId, Did) SELECT VoipId, Did FROM sms WHERE Did = ? AND Contact = ? AND VoipId IS NOT NULL", key)
            for table in ["sms", "draft", "archived"] {
                try db.run("DELETE FROM \(table) WHERE Did = ? AND Contact = ?", key)
            }
        }
    }

    /// Removes everything that belongs to numbers other than these.
    public func deleteAll(exceptDIDs dids: Set<String>) throws {
        let numbers = Self.list(dids)
        try db.transaction {
            for table in ["sms", "deleted", "draft", "archived"] {
                try db.run("DELETE FROM \(table) WHERE Did NOT IN \(numbers.sql)", numbers.values)
            }
        }
    }

    public func deleteAll() throws { try deleteAll(exceptDIDs: []) }

    // MARK: - Import and export

    /// Writes a copy of the database, which the Android app can import too.
    public func export(to destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        try db.run("VACUUM INTO ?", [.text(destination.path)])
        let copy = try SQLiteConnection(path: destination.path)
        try copy.run("PRAGMA user_version = \(Self.schemaVersion)")
    }

    /// Replaces the database with an exported one. Checks it first, and keeps the current one if it's no good.
    public func importDatabase(from source: URL) throws {
        let files = FileManager.default
        let candidate = url.appendingPathExtension("import")
        try? files.removeItem(at: candidate)
        try files.copyItem(at: source, to: candidate)
        defer { try? files.removeItem(at: candidate) }

        do {
            let damaged = DatabaseError(message: "This isn't an exported message database, or it's damaged.")
            do {
                let check = try SQLiteConnection(path: candidate.path)
                guard try check.query("PRAGMA quick_check", [], { $0.text(0) }).first == "ok" else { throw damaged }
                let version = try check.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
                guard (Self.oldestImportableVersion...Self.schemaVersion).contains(version) else {
                    throw DatabaseError(message: "This database is from a version of the app that isn't supported.")
                }
                guard try !check.query("SELECT 1 FROM sqlite_master WHERE name = 'sms'", [], { _ in }).isEmpty else { throw damaged }
            } catch let error as DatabaseError where error.message.contains("not a database") || error.message.contains("malformed") {
                throw damaged
            }
            // Brings an older one up to date, and fails here rather than after the swap if it can't be read.
            let upgraded = try Self.open(candidate)
            _ = try upgraded.query("SELECT \(Self.columns) FROM sms LIMIT 1", [], Self.message)
            for table in ["archived", "draft", "deleted"] { try upgraded.run("SELECT * FROM \(table) LIMIT 1") }
        }

        // Copied through SQLite rather than by swapping files, so there is never a moment without a database.
        try db.run("ATTACH DATABASE ? AS imported", [.text(candidate.path)])
        defer { try? db.run("DETACH DATABASE imported") }
        try db.transaction {
            for (table, columns) in [
                ("sms", Self.columns), ("archived", "DatabaseId, Did, Contact, Archived"),
                ("draft", "DatabaseId, Did, Contact, Text"), ("deleted", "DatabaseId, VoipId, Did"),
            ] {
                try db.run("DELETE FROM main.\(table)")
                try db.run("INSERT INTO main.\(table) (\(columns)) SELECT \(columns) FROM imported.\(table)")
            }
        }
    }
}
