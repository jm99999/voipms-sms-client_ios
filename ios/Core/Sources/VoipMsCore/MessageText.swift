import Foundation

/// SMS length rules, ported from `utils/text.kt`.
public enum MessageText {
    /// VoIP.ms counts UTF-8 bytes, not characters: "é" is two of these, and an emoji four or more.
    public static let maxSMSBytes = 160
    public static let maxMMSBytes = 2048

    /// Splits a text into as many messages as it takes, without cutting a character in half.
    public static func split(_ text: String, maxBytes: Int = maxSMSBytes) -> [String] {
        var parts: [String] = []
        var current = ""
        var count = 0
        for character in text {
            let size = character.utf8.count
            if count > 0, count + size > maxBytes {
                parts.append(current)
                current = ""
                count = 0
            }
            current.append(character)
            count += size
        }
        parts.append(current)
        return parts
    }

    /// What the composer shows: nothing for a short text, "8" near the end of the first message, and
    /// "150 / 2" from the second message on.
    public static func counter(for text: String) -> String? {
        let parts = split(text)
        let left = max(0, maxSMSBytes - (parts.last?.utf8.count ?? 0))
        if parts.count > 1 { return "\(left) / \(parts.count)" }
        return left <= 10 ? "\(left)" : nil
    }

    /// Tidies a text from the API: a trailing newline on received texts, and backslashes that VoIP.ms
    /// sometimes puts in front of quotes.
    static func cleaned(_ text: String, isIncoming: Bool) -> String {
        var result = ""
        var backslashes = 0
        for character in text {
            if character == "\\" {
                backslashes += 1
                continue
            }
            if character != "\"", character != "'" { result += String(repeating: "\\", count: backslashes) }
            backslashes = 0
            result.append(character)
        }
        result += String(repeating: "\\", count: backslashes)
        if isIncoming, result.hasSuffix("\n") { result.removeLast() }
        return result
    }
}
