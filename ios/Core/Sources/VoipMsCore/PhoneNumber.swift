import Foundation

/// Phone number rules, ported from `utils/did.kt`.
public enum PhoneNumber {
    public static func digits(_ string: String) -> String {
        String(string.unicodeScalars.filter { ("0"..."9").contains($0) }.map(Character.init))
    }

    /// `(XXX) XXX-XXXX` for ten digits, or eleven with a leading one. Anything else stays as it is.
    public static func formatted(_ number: String) -> String {
        var digits = Substring(number)
        if digits.count == 11, digits.first == "1" { digits = digits.dropFirst() }
        guard digits.count == 10, digits.allSatisfy(\.isNumber) else { return number }
        return "(\(digits.prefix(3))) \(digits.dropFirst(3).prefix(3))-\(digits.suffix(4))"
    }

    /// The form VoIP.ms uses for its own numbers: digits only, without the country code for US and
    /// Canadian numbers. Returns nil if there is something other than digits in it.
    public static func normalized(_ number: String) -> String? {
        var result = Substring(number.trimmingCharacters(in: .whitespaces))
        if result.hasPrefix("+1") {
            result = result.dropFirst(2)
        } else if result.hasPrefix("+") {
            result = result.dropFirst()
        }
        guard !result.isEmpty, digits(String(result)) == result else { return nil }
        return String(result)
    }

    /// Turns a typed or picked number into one that can be texted. VoIP.ms texts US and Canadian
    /// numbers and short codes, so anything else is refused here instead of failing when sent.
    public static func recipient(_ typed: String) -> String? {
        guard typed.allSatisfy({ $0.isNumber || $0.isWhitespace || "+-().\u{2011}\u{2013}".contains($0) }) else { return nil }
        let hasPlus = typed.trimmingCharacters(in: .whitespaces).hasPrefix("+")
        var result = digits(typed)
        if result.count == 11, result.hasPrefix("1") { result.removeFirst() } else if hasPlus { return nil }
        return result.count == 10 || (3...6).contains(result.count) ? result : nil
    }
}
