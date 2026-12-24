import Foundation

/// A conversation is one of your numbers (a "DID" at VoIP.ms) together with someone else's number.
public struct ConversationID: Hashable, Sendable, Codable {
    public var did: String
    public var contact: String

    public init(did: String, contact: String) {
        self.did = did
        self.contact = contact
    }

    /// One string for notifications and view identity.
    public var string: String { "\(did)-\(contact)" }

    public init?(string: String) {
        let parts = string.split(separator: "-")
        guard parts.count == 2 else { return nil }
        self.init(did: String(parts[0]), contact: String(parts[1]))
    }
}

public struct Message: Identifiable, Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case received, sending, sent, notSent
    }

    /// The row in the local database.
    public var id: Int64
    /// The ID at VoIP.ms, once it has one.
    public var voipID: Int64?
    public var date: Date
    public var isIncoming: Bool
    public var conversationID: ConversationID
    public var text: String
    /// Links to pictures and other files. For files sent from here: `local:` and a file name.
    public var media: [String]
    public var isUnread: Bool
    public var status: Status

    public init(
        id: Int64, voipID: Int64?, date: Date, isIncoming: Bool, conversationID: ConversationID,
        text: String, media: [String] = [], isUnread: Bool = false, status: Status
    ) {
        self.id = id
        self.voipID = voipID
        self.date = date
        self.isIncoming = isIncoming
        self.conversationID = conversationID
        self.text = text
        self.media = media
        self.isUnread = isUnread
        self.status = status
    }

    public var summary: String {
        if !text.isEmpty { return text }
        return media.isEmpty ? "(empty message)" : "Attachment"
    }
}

public struct Conversation: Identifiable, Hashable, Sendable {
    public var id: ConversationID
    /// The newest message, or while searching the newest one that matches. Nil if there is only a draft.
    public var message: Message?
    public var draft: String?
    public var unreadCount: Int
    public var isArchived: Bool

    public init(id: ConversationID, message: Message?, draft: String? = nil, unreadCount: Int = 0, isArchived: Bool = false) {
        self.id = id
        self.message = message
        self.draft = draft
        self.unreadCount = unreadCount
        self.isArchived = isArchived
    }
}

/// A message as VoIP.ms reports it.
public struct ServerMessage: Hashable, Sendable {
    public var voipID: Int64
    public var date: Date
    public var isIncoming: Bool
    public var conversationID: ConversationID
    public var text: String
    public var media: [String]

    public init(voipID: Int64, date: Date, isIncoming: Bool, conversationID: ConversationID, text: String, media: [String] = []) {
        self.voipID = voipID
        self.date = date
        self.isIncoming = isIncoming
        self.conversationID = conversationID
        self.text = text
        self.media = media
    }
}

/// One of the phone numbers on the VoIP.ms account.
public struct AccountNumber: Hashable, Sendable, Identifiable {
    public var did: String
    public var description: String
    public var isSMSEnabled: Bool
    public var id: String { did }

    public init(did: String, description: String, isSMSEnabled: Bool) {
        self.did = did
        self.description = description
        self.isSMSEnabled = isSMSEnabled
    }
}
