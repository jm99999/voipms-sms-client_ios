import Foundation
import UIKit
import VoipMsCore

/// Made-up messages for screenshots and trying things out. Start the app with `-demo YES`.
/// Nothing reaches VoIP.ms, and the real account and messages aren't touched.
enum Demo {
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "demo") }

    /// The screen to start with, for screenshots: `-demoScreen conversation`.
    static var screen: String { isOn ? UserDefaults.standard.string(forKey: "demoScreen") ?? "" : "" }

    static let home = "6145550100"
    static let work = "6145550147"
    /// One without a name, as they all are at first.
    static let unnamed = "2165550188"

    static func services() -> AppServices {
        let folder = URL.temporaryDirectory.appendingPathComponent("Demo")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: "voipms.sms.demo")!
        defaults.removePersistentDomain(forName: "voipms.sms.demo")
        var settings = AccountSettings()
        settings.numbers = [
            NumberSettings(did: home, place: "Columbus, OH", label: "Home"),
            NumberSettings(did: work, place: "Columbus, OH", label: "Workshop"),
            NumberSettings(did: unnamed, place: "Cleveland, OH"),
        ]
        settings.hasHistory = true
        defaults.set(try? JSONEncoder().encode(settings), forKey: "account")
        return AppServices(
            defaults: defaults,
            databaseURL: folder.appendingPathComponent("sms.db"),
            media: MediaStore(sentFolder: folder.appendingPathComponent("Sent"), cacheFolder: folder.appendingPathComponent("Cache")),
            transport: DemoTransport(),
            loadCredentials: { Credentials(email: "demo@example.com", password: "") },
            saveCredentials: { _ in },
            usesSystem: false,
            prepare: fill,
            contacts: ContactDirectory([
                ContactEntry(name: "Maya Lindqvist", number: "6145550122", label: "mobile"),
                ContactEntry(name: "Alex Romero", number: "6145550111", label: "mobile"),
                ContactEntry(name: "Riverside Garden Center", number: "6145550133", label: "work"),
                ContactEntry(name: "Dana Whitfield", number: "6145550144", label: "home"),
            ])
        )
    }

    private static func fill(_ model: AppModel) async {
        let services = model.services
        do {
            let store = try MessageStore(url: services.databaseURL)
            var voipID: Int64 = 1000
            func add(_ did: String, _ contact: String, unread: Bool = false, _ lines: [(minutesAgo: Double, isIncoming: Bool, text: String)]) async throws {
                _ = try await store.insert(lines.map { line in
                    voipID += 1
                    return ServerMessage(
                        voipID: voipID, date: Date(timeIntervalSinceNow: -line.minutesAgo * 60), isIncoming: line.isIncoming,
                        conversationID: ConversationID(did: did, contact: contact), text: line.text
                    )
                }, markUnread: false)
                if unread { try await store.markUnread(ConversationID(did: did, contact: contact)) }
            }
            try await add(home, "6145550122", [
                (1500, true, "Are we still on for the trail on Saturday?"),
                (1490, false, "Yes! Forecast says sunny, high of 61."),
                (1488, true, "Perfect. I'll bring the good thermos ☕️"),
                (42, true, "Which entrance should we meet at? There's a map at https://example.com/trails"),
                (38, false, "North lot, by the big sign. 9:30?"),
                (36, true, "9:30 works. Alex might come along too"),
            ])
            try await add(home, "6145550111", unread: true, [(130, false, "Maya says you're in for Saturday?"), (12, true, "Count me in! Can someone pick me up on the way?")])
            try await add(home, "22395", [(300, true, "Your verification code is 481 226. It expires in 10 minutes.")])
            try await add(work, "6145550133", unread: true, [(1700, false, "Hi, is the cedar mulch back in stock?"), (95, true, "It is! We're holding six bags for you until Friday.")])
            try await add(work, "6145550144", [(4300, true, "Thanks for fixing the gate so quickly"), (4290, false, "Any time!")])
            try await add(work, "6145550199", [(8700, true, "Wrong number, sorry!")])
            try await add(unnamed, "6145550111", unread: true, [(22, true, "Is this your Cleveland number?")])
            try await store.setDraft("Happy to help with the", for: ConversationID(did: work, contact: "6145550144"))

            let maya = ConversationID(did: home, contact: "6145550122")
            let link = try services.media.saveSent(OutgoingPicture(data: landscape(), mimeType: "image/jpeg", fileExtension: "jpg"))
            let picture = try await store.insertOutgoing(["This is the view from up there"], media: [link], to: maya)
            try await store.markSent(picture[0].id, voipID: 5000, date: Date(timeIntervalSinceNow: -34 * 60))
            if screen == "conversation" { model.selection = maya }
            if screen == "number" {
                model.onlyDID = work
                model.selection = ConversationID(did: work, contact: "6145550133")
            }
        } catch {
            Log.error("Couldn't set up the demo: \(error.localizedDescription)")
        }
    }

    private static func landscape() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 800)).jpegData(withCompressionQuality: 0.8) { context in
            let colors = [UIColor.systemOrange.cgColor, UIColor.systemPink.cgColor, UIColor.systemIndigo.cgColor]
            let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 0.5, 1])!
            context.cgContext.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 700), end: .zero, options: [.drawsAfterEndLocation])
            for (index, height) in [420.0, 540, 660].enumerated() {
                let hills = UIBezierPath()
                hills.move(to: CGPoint(x: 0, y: 800))
                for x in stride(from: 0.0, through: 1200, by: 20) {
                    hills.addLine(to: CGPoint(x: x, y: height + sin(x / 140 + Double(index) * 2) * 60))
                }
                hills.addLine(to: CGPoint(x: 1200, y: 800))
                UIColor(hue: 0.65, saturation: 0.5, brightness: 0.45 - Double(index) * 0.13, alpha: 1).setFill()
                hills.fill()
            }
        }
    }
}

private actor DemoTransport: VoipMsTransport {
    private var nextID = 9000

    func post(_ fields: [(name: String, value: String)]) async throws -> Data {
        try await Task.sleep(for: .milliseconds(600))
        switch fields.first(where: { $0.name == "method" })?.value {
        case "sendSMS", "sendMMS":
            nextID += 1
            return Data(#"{"status":"success","sms":\#(nextID),"mms":\#(nextID)}"#.utf8)
        case "getDIDsInfo":
            return Data("""
                {"status":"success","dids":[{"did":"\(Demo.home)","description":"Columbus, OH","sms_enabled":"1"},
                {"did":"\(Demo.work)","description":"Columbus, OH","sms_enabled":"1"},
                {"did":"\(Demo.unnamed)","description":"Cleveland, OH","sms_enabled":"1"}]}
                """.utf8)
        default:
            return Data(#"{"status":"no_sms"}"#.utf8)
        }
    }
}
