import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct Credentials: Sendable, Equatable {
    /// The e-mail address used to sign in at voip.ms.
    public var email: String
    /// The API password, which isn't the account password.
    public var password: String

    public init(email: String, password: String) {
        self.email = email
        self.password = password
    }
}

public enum VoipMsError: LocalizedError, Equatable {
    /// The request can't have reached VoIP.ms, so it's safe to repeat.
    case unreachable(String)
    /// The connection failed later on. VoIP.ms may have acted on the request.
    case interrupted(String)
    case badResponse
    case api(String)

    public var errorDescription: String? {
        switch self {
        case .unreachable(let reason), .interrupted(let reason): "Couldn't reach VoIP.ms: \(reason)"
        case .badResponse: "VoIP.ms sent an answer the app couldn't read."
        case .api(let status):
            switch status {
            case "invalid_credentials", "missing_credentials":
                "VoIP.ms didn't accept the e-mail address and API password."
            case "api_not_enabled": "API access is turned off in your VoIP.ms account."
            case "ip_not_enabled": "VoIP.ms doesn't allow API access from this network. Add 0.0.0.0 to the allowed IP addresses in the API settings."
            case "invalid_dst": "That isn't a number VoIP.ms can text."
            case "invalid_sms", "missing_sms", "message_empty": "The message is empty or can't be sent as a text."
            case "sms_toolong": "The message is too long."
            case "limit_reached": "Your VoIP.ms account has reached its limit for sending texts. VoIP.ms support can raise it."
            case "sms_failed": "VoIP.ms couldn't send it. If this keeps happening, contact VoIP.ms support."
            default: "VoIP.ms reported an error: \(status)"
            }
        }
    }
}

/// Sends one request to the API. Tests use their own.
public protocol VoipMsTransport: Sendable {
    func post(_ fields: [(name: String, value: String)]) async throws -> Data
}

public struct VoipMsHTTPTransport: VoipMsTransport {
    private static let endpoint = URL(string: "https://voip.ms/api/v1/rest.php")!
    private let session: URLSession

    public init(timeout: TimeInterval = 30) {
        // Nothing about the requests or answers is kept on disk.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        session = URLSession(configuration: configuration)
    }

    public func post(_ fields: [(name: String, value: String)]) async throws -> Data {
        let boundary = "voipms-\(UUID().uuidString)"
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.multipartBody(fields, boundary: boundary)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed:
                throw VoipMsError.unreachable(error.localizedDescription)
            default: throw VoipMsError.interrupted(error.localizedDescription)
            }
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw VoipMsError.interrupted("HTTP \(status)") }
        return data
    }

    /// VoIP.ms only reads multipart forms.
    static func multipartBody(_ fields: [(name: String, value: String)], boundary: String) -> Data {
        var body = Data()
        for field in fields {
            body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field.name)\"\r\n\r\n".utf8)
            body += Data(field.value.utf8)
            body += Data("\r\n".utf8)
        }
        return body + Data("--\(boundary)--\r\n".utf8)
    }
}

/// The VoIP.ms calls the app uses, ported from the workers in `sms/workers`.
public struct VoipMsAPI: Sendable {
    /// VoIP.ms works in this time zone.
    public static let timeZone = TimeZone(identifier: "America/New_York")!

    private let credentials: Credentials
    private let transport: any VoipMsTransport

    public init(credentials: Credentials, transport: any VoipMsTransport = VoipMsHTTPTransport()) {
        self.credentials = credentials
        self.transport = transport
    }

    /// The numbers on the account. Also how a sign-in is checked.
    public func numbers() async throws -> [AccountNumber] {
        struct Response: Decodable {
            struct Number: Decodable {
                var did: Lenient
                var description: Lenient?
                var sms_enabled: Lenient?
            }
            var dids: [Number]?
        }
        let response: Response? = try await call("getDIDsInfo", emptyStatuses: ["no_did"])
        return (response?.dids ?? []).compactMap { number in
            guard let did = PhoneNumber.normalized(number.did.string) else { return nil }
            return AccountNumber(did: did, description: number.description?.string ?? "", isSMSEnabled: number.sms_enabled?.string == "1")
        }
    }

    /// The SMS and MMS of all numbers between two days, both included. VoIP.ms allows up to 92 days.
    public func messages(from: Date, to: Date) async throws -> [ServerMessage] {
        struct Response: Decodable {
            struct Item: Decodable {
                var id: Lenient
                var date: Lenient
                var type: Lenient
                var did: Lenient
                var contact: Lenient
                var message: Lenient?
                var col_media1: Lenient?
                var col_media2: Lenient?
                var col_media3: Lenient?
            }
            var sms: [Item]?
        }
        let day = Self.formatter("yyyy-MM-dd")
        let response: Response? = try await call("getMMS", [
            ("from", day.string(from: from)), ("to", day.string(from: to)), ("limit", "1000000"),
            ("timezone", "-5"), ("all_messages", "1"),
        ], emptyStatuses: ["no_sms", "no_mms"])

        let time = Self.formatter("yyyy-MM-dd HH:mm:ss")
        return try (response?.sms ?? []).compactMap { item in
            let media = [item.col_media1, item.col_media2, item.col_media3]
                .compactMap { $0?.string }
                .filter { !$0.isEmpty }
                .map { $0.contains("://") ? $0 : "https://voip.ms/" + $0.drop { $0 == "/" } }
            guard item.message != nil || !media.isEmpty else { return nil }
            guard let id = Int64(item.id.string), let date = time.date(from: item.date.string),
                  let did = PhoneNumber.normalized(item.did.string) else { throw VoipMsError.badResponse }
            // Some senders aren't numbers. One of those must not stop all the others from arriving.
            guard let contact = PhoneNumber.normalized(item.contact.string) else { return nil }
            let isIncoming = item.type.string == "1"
            return ServerMessage(
                voipID: id, date: date, isIncoming: isIncoming, conversationID: ConversationID(did: did, contact: contact),
                text: MessageText.cleaned(item.message?.string ?? "", isIncoming: isIncoming), media: media
            )
        }
    }

    /// Sends a text of up to 160 bytes and returns its ID.
    public func sendSMS(_ text: String, to id: ConversationID) async throws -> Int64 {
        struct Response: Decodable { var sms: Lenient? }
        let response: Response? = try await call("sendSMS", [("did", id.did), ("dst", id.contact), ("message", text)], isRepeatable: false)
        return try Self.sentID(response?.sms)
    }

    /// Sends a message with up to three files and returns its ID.
    public func sendMMS(_ text: String, media: [(data: Data, mimeType: String)], to id: ConversationID) async throws -> Int64 {
        struct Response: Decodable { var mms: Lenient? }
        var fields = [("did", id.did), ("dst", id.contact), ("message", text)]
        for (index, file) in media.prefix(3).enumerated() {
            fields.append(("media\(index + 1)", "data:\(file.mimeType);base64,\(file.data.base64EncodedString())"))
        }
        let response: Response? = try await call("sendMMS", fields, isRepeatable: false)
        return try Self.sentID(response?.mms)
    }

    private static func sentID(_ value: Lenient?) throws -> Int64 {
        guard let value, let id = Int64(value.string), id != 0 else { throw VoipMsError.badResponse }
        return id
    }

    /// - Parameters:
    ///   - emptyStatuses: Statuses that only mean there is nothing to return.
    ///   - isRepeatable: Whether to try again if the connection fails along the way. Not for sending: the
    ///     first try may have gone through, and the text would arrive twice.
    private func call<Response: Decodable>(
        _ method: String, _ parameters: [(String, String)] = [], emptyStatuses: Set<String> = [], isRepeatable: Bool = true
    ) async throws -> Response? {
        let fields = [
            ("api_username", credentials.email), ("api_password", credentials.password), ("method", method), ("content_type", "json"),
        ] + parameters

        var attempt = 1
        let data: Data
        while true {
            do {
                data = try await transport.post(fields.map { (name: $0.0, value: $0.1) })
                break
            } catch let error as VoipMsError {
                let canRepeat = if case .unreachable = error { true } else { isRepeatable }
                guard canRepeat, attempt < 3 else { throw error }
                attempt += 1
                try await Task.sleep(nanoseconds: 500_000_000)
            }
        }

        let decoder = JSONDecoder()
        guard let status = try? decoder.decode(ResponseStatus.self, from: data).status.string, !status.isEmpty else { throw VoipMsError.badResponse }
        if emptyStatuses.contains(status) { return nil }
        guard status == "success" else { throw VoipMsError.api(status) }
        guard let response = try? decoder.decode(Response.self, from: data) else { throw VoipMsError.badResponse }
        return response
    }

    static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }
}

private struct ResponseStatus: Decodable { var status: Lenient }

/// The API isn't consistent about what is a string and what is a number.
struct Lenient: Decodable {
    var string: String

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            self.string = string
        } else if let int = try? container.decode(Int64.self) {
            string = String(int)
        } else {
            string = String(try container.decode(Double.self))
        }
    }
}
