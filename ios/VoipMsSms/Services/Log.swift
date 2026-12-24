import Foundation
import os

/// Recent events, for Settings > Log. Never put message text, names, phone numbers or passwords in it.
nonisolated enum Log {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "VoipMsSms", category: "app")
    private static let state = OSAllocatedUnfairLock(initialState: State())
    private static let capacity = 1000

    private struct State {
        var lines: [String] = []
        var file: URL?
    }

    static func info(_ message: String) { add(message, .info) }
    static func error(_ message: String) { add("Error: " + message, .error) }

    static var lines: [String] { state.withLock { $0.lines } }

    /// Keeps the lines in a file, so they survive iOS closing the app.
    static func keepOnDisk(at url: URL) {
        let earlier = (try? String(contentsOf: url, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        state.withLock {
            $0.lines = Array((earlier + $0.lines).suffix(capacity))
            $0.file = url
        }
    }

    static func save() {
        let (lines, file) = state.withLock { ($0.lines, $0.file) }
        guard let file else { return }
        try? Data((lines.joined(separator: "\n") + "\n").utf8)
            .write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func add(_ message: String, _ level: OSLogType) {
        logger.log(level: level, "\(message, privacy: .public)")
        let line = "\(Date.now.ISO8601Format()) \(message)"
        state.withLock {
            $0.lines.append(line)
            if $0.lines.count > capacity { $0.lines.removeFirst($0.lines.count - capacity) }
        }
    }
}
