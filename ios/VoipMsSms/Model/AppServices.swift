import Foundation
import VoipMsCore

/// What the model needs from outside, so that tests and the demo can bring their own.
struct AppServices {
    var defaults: UserDefaults
    var databaseURL: URL
    var media: MediaStore
    var transport: any VoipMsTransport
    var loadCredentials: () throws -> Credentials?
    var saveCredentials: (Credentials?) throws -> Void
    /// Off for tests and the demo: no permission questions, and contacts that are made up.
    var usesSystem = true
    /// Runs before the database is opened.
    var prepare: ((AppModel) async -> Void)?
    var contacts = ContactDirectory()

    static func live() -> AppServices {
        let support = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return AppServices(
            defaults: .standard,
            databaseURL: support.appendingPathComponent("sms.db"),
            media: MediaStore(
                sentFolder: support.appendingPathComponent("SentMedia"),
                cacheFolder: URL.cachesDirectory.appendingPathComponent("Media")
            ),
            transport: VoipMsHTTPTransport(),
            loadCredentials: Keychain.load,
            saveCredentials: Keychain.save
        )
    }
}
