import Foundation
import VoipMsCore

/// One of the account's numbers, and what to do with it. The same choices as in the Android app.
nonisolated struct NumberSettings: Codable, Equatable, Identifiable, Sendable {
    var did: String
    var name = ""
    var downloadsMessages = true
    var showsConversations = true
    var notifies = true
    var id: String { did }

    var title: String { name.isEmpty ? PhoneNumber.formatted(did) : name }
}

/// What happened in one background check. A few are kept, so the settings can show how often iOS lets the
/// app run.
nonisolated struct BackgroundCheck: Codable, Equatable, Identifiable, Sendable {
    enum Trigger: String, Codable, Sendable { case refresh, processing, manual }

    var date: Date
    var trigger: Trigger
    var seconds: Double
    var newMessages: Int
    /// Nil if it worked.
    var problem: String?
    var id: Date { date }
}

nonisolated struct AccountSettings: Codable, Equatable, Sendable {
    var numbers: [NumberSettings] = []
    /// How far back to download messages.
    var startDate = Calendar.current.date(byAdding: .day, value: -30, to: .now) ?? .now
    /// Off until everything since the start date has been downloaded once.
    var hasHistory = false
    var lastSync: Date?
    var restoresDeleted = false
    var backgroundChecks: [BackgroundCheck] = []

    var downloadedDIDs: Set<String> { Set(numbers.filter(\.downloadsMessages).map(\.did)) }
    var shownNumbers: [NumberSettings] { numbers.filter(\.showsConversations) }

    /// Takes over the numbers from the account, keeping the choices already made.
    mutating func update(with account: [AccountNumber]) {
        numbers = account.filter(\.isSMSEnabled).map { number in
            var settings = numbers.first { $0.did == number.did } ?? NumberSettings(did: number.did)
            settings.name = number.description
            return settings
        }
    }
}
