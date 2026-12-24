import Foundation

/// Downloads messages into the database, ported from `SyncWorker.kt`.
public struct Synchronizer: Sendable {
    public enum Scope: Sendable, Equatable {
        /// From the day of the last successful sync on, or of the newest message if that isn't known.
        ///
        /// The Android app always goes by the newest message. But that can be one sent from here a moment
        /// ago, and then anything received since the last sync would be skipped.
        case recent(since: Date?)
        /// Everything since the start date.
        case full(restoreDeleted: Bool)
    }

    private let api: VoipMsAPI
    private let store: MessageStore

    public init(api: VoipMsAPI, store: MessageStore) {
        self.api = api
        self.store = store
    }

    /// Returns the messages that weren't here before. Nothing is saved unless everything was downloaded,
    /// so the next `.recent` sync can't skip a gap.
    public func sync(
        _ scope: Scope, dids: Set<String>, startDate: Date, markUnread: Bool = true, now: Date = Date(),
        onProgress: @Sendable (Double) async -> Void = { _ in }
    ) async throws -> [Message] {
        guard !dids.isEmpty else { return [] }
        var start = startDate
        var restoreDeleted = false
        switch scope {
        case .recent(let lastSync?): start = lastSync.addingTimeInterval(-3600)
        case .recent(nil): start = try await store.newestDate(dids: dids) ?? startDate
        case .full(let restore): restoreDeleted = restore
        }

        let periods = Self.periods(from: start, to: now)
        var received: [ServerMessage] = []
        for (index, period) in periods.enumerated() {
            try Task.checkCancellation()
            // One request for all numbers. The API has a limit per minute, and this keeps well clear of it.
            received += try await api.messages(from: period.from, to: period.to).filter { dids.contains($0.conversationID.did) }
            await onProgress(Double(index + 1) / Double(periods.count))
        }
        return try await store.insert(received, restoreDeleted: restoreDeleted, markUnread: markUnread)
    }

    /// Splits the time into pieces of at most 90 days, oldest first.
    static func periods(from: Date, to: Date) -> [(from: Date, to: Date)] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = VoipMsAPI.timeZone
        let last = calendar.startOfDay(for: to)
        // The newest message can carry a time slightly ahead of this device's clock.
        var start = min(calendar.startOfDay(for: from), last)
        var periods: [(from: Date, to: Date)] = []
        while let end = calendar.date(byAdding: .day, value: 90, to: start), end < last {
            periods.append((start, end))
            start = end
        }
        periods.append((start, last))
        return periods
    }
}
