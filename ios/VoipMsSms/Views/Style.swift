import SwiftUI

// Adapted from SwiftGMessages (MIT License, see THIRD-PARTY.md).
enum Style {
    static let outgoingBubble = Color(red: 0, green: 0.48, blue: 1)
    static let incomingBubble = Color(uiColor: .secondarySystemBackground)

    static func initials(for title: String) -> String {
        let words = title.split(whereSeparator: { " -_".contains($0) }).filter { $0.first?.isLetter == true }
        return words.prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }

    /// The same colour for the same number each time.
    static func avatarColor(for number: String) -> Color {
        let hash = number.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.55, brightness: 0.72)
    }
}

/// Says which of the user's numbers a conversation belongs to.
struct NumberTag: View {
    let number: NumberSettings

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Style.avatarColor(for: number.did)).frame(width: 7, height: 7)
            Text(number.fullTitle).lineLimit(1).monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.primary)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Your number: \(number.fullTitle)")
    }
}

struct AvatarView: View {
    let title: String
    let number: String
    var size: CGFloat = 48

    var body: some View {
        let initials = Style.initials(for: title)
        ZStack {
            Circle().fill(Style.avatarColor(for: number))
            Group {
                if initials.isEmpty {
                    Image(systemName: "person.fill")
                } else {
                    Text(initials)
                }
            }
            .font(.system(size: size * 0.36, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
