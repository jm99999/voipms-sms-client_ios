import Foundation
import Testing
@testable import VoipMsCore

@Suite struct TextAndNumberTests {
    @Test func formatsNumbers() {
        #expect(PhoneNumber.formatted("6145550123") == "(614) 555-0123")
        #expect(PhoneNumber.formatted("16145550123") == "(614) 555-0123")
        #expect(PhoneNumber.formatted("22395") == "22395")
        #expect(PhoneNumber.formatted("442071234567") == "442071234567")
    }

    @Test func normalizesNumbersFromTheAPI() {
        #expect(PhoneNumber.normalized("+16145550123") == "6145550123")
        #expect(PhoneNumber.normalized("+442071234567") == "442071234567")
        #expect(PhoneNumber.normalized("22395") == "22395")
        #expect(PhoneNumber.normalized("someone@example.com") == nil)
        #expect(PhoneNumber.normalized("") == nil)
    }

    @Test func acceptsOnlyNumbersThatCanBeTexted() {
        #expect(PhoneNumber.recipient("(614) 555-0123") == "6145550123")
        #expect(PhoneNumber.recipient("+1 614 555 0123") == "6145550123")
        #expect(PhoneNumber.recipient("1-614-555-0123") == "6145550123")
        #expect(PhoneNumber.recipient("22395") == "22395")
        #expect(PhoneNumber.recipient("+44 20 7123 4567") == nil)
        #expect(PhoneNumber.recipient("555-0123") == nil)
        #expect(PhoneNumber.recipient("Maya") == nil)
        #expect(PhoneNumber.recipient("") == nil)
    }

    @Test func splitsByBytesWithoutCuttingCharacters() {
        #expect(MessageText.split("") == [""])
        #expect(MessageText.split(String(repeating: "a", count: 160)).count == 1)
        #expect(MessageText.split(String(repeating: "a", count: 161)).map(\.count) == [160, 1])
        #expect(MessageText.split(String(repeating: "é", count: 81)).map(\.count) == [80, 1])
        let family = "👨‍👩‍👧‍👦"
        let text = String(repeating: "a", count: 150) + family + "b"
        #expect(MessageText.split(text) == [String(repeating: "a", count: 150), family + "b"])
        #expect(MessageText.split(text).joined() == text)
    }

    @Test func showsACounterOnlyWhenItMatters() {
        #expect(MessageText.counter(for: "Hello") == nil)
        #expect(MessageText.counter(for: String(repeating: "a", count: 149)) == nil)
        #expect(MessageText.counter(for: String(repeating: "a", count: 150)) == "10")
        #expect(MessageText.counter(for: String(repeating: "a", count: 160)) == "0")
        #expect(MessageText.counter(for: String(repeating: "a", count: 170)) == "150 / 2")
    }

    @Test func cleansTextsFromTheAPI() {
        #expect(MessageText.cleaned("It\\'s \\\\\\\"fine\\\"\n", isIncoming: true) == "It's \"fine\"")
        #expect(MessageText.cleaned("C:\\temp\\", isIncoming: false) == "C:\\temp\\")
        #expect(MessageText.cleaned("two\n\n", isIncoming: true) == "two\n")
        #expect(MessageText.cleaned("kept\n", isIncoming: false) == "kept\n")
    }

    @Test func conversationIDsSurviveNotifications() {
        let id = ConversationID(did: "6145550100", contact: "22395")
        #expect(ConversationID(string: id.string) == id)
        #expect(ConversationID(string: "nonsense") == nil)
    }
}
