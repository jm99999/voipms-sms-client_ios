import Foundation
import Testing
@testable import VoipMsCore

actor FakeTransport: VoipMsTransport {
    enum Answer { case json(String), failure(VoipMsError) }
    private var answers: [Answer]
    private(set) var requests: [[String: String]] = []

    init(_ answers: [Answer]) { self.answers = answers }

    func post(_ fields: [(name: String, value: String)]) async throws -> Data {
        requests.append(Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value) }))
        switch answers.count > 1 ? answers.removeFirst() : answers[0] {
        case .json(let text): return Data(text.utf8)
        case .failure(let error): throw error
        }
    }
}

func makeAPI(_ answers: FakeTransport.Answer...) -> (VoipMsAPI, FakeTransport) {
    let transport = FakeTransport(answers)
    return (VoipMsAPI(credentials: Credentials(email: "a@example.com", password: "secret"), transport: transport), transport)
}

@Suite struct APITests {
    @Test func listsNumbers() async throws {
        let (api, transport) = makeAPI(.json("""
            {"status":"success","dids":[
              {"did":"6145550100","description":"Home","sms_enabled":"1"},
              {"did":6145550101,"description":"Fax","sms_enabled":0}]}
            """))
        let numbers = try await api.numbers()
        #expect(numbers.map(\.did) == ["6145550100", "6145550101"])
        #expect(numbers.map(\.isSMSEnabled) == [true, false])
        let request = await transport.requests[0]
        #expect(request["method"] == "getDIDsInfo" && request["api_username"] == "a@example.com" && request["api_password"] == "secret")
    }

    @Test func anAccountWithoutNumbersIsNotAnError() async throws {
        #expect(try await makeAPI(.json(#"{"status":"no_did"}"#)).0.numbers().isEmpty)
    }

    @Test func readsMessages() async throws {
        let (api, transport) = makeAPI(.json("""
            {"status":"success","sms":[
              {"id":"101","date":"2026-07-04 09:30:00","type":"1","did":"6145550100","contact":"+16145550111","message":"Morning\\n","col_media1":"","col_media2":null},
              {"id":102,"date":"2026-12-24 09:30:00","type":0,"did":"6145550100","contact":"6145550111","message":null,"col_media1":"https://voip.ms/x.jpg","col_media2":"media/y.png"},
              {"id":"103","date":"2026-12-24 09:31:00","type":"1","did":"6145550100","contact":"alerts@example.com","message":"From an address"},
              {"id":"104","date":"2026-12-24 09:32:00","type":"1","did":"6145550100","contact":"22395","message":null}]}
            """))
        let day = ISO8601DateFormatter().date(from: "2026-12-24T03:00:00Z")!
        let messages = try await api.messages(from: day, to: day)
        #expect(messages.map(\.voipID) == [101, 102])
        #expect(messages[0].text == "Morning" && messages[0].isIncoming && messages[0].conversationID == alex)
        // New York is four hours behind UTC in July and five in December.
        #expect(messages[0].date == ISO8601DateFormatter().date(from: "2026-07-04T13:30:00Z"))
        #expect(messages[1].date == ISO8601DateFormatter().date(from: "2026-12-24T14:30:00Z"))
        #expect(messages[1].media == ["https://voip.ms/x.jpg", "https://voip.ms/media/y.png"] && !messages[1].isIncoming)
        let request = await transport.requests[0]
        #expect(request["from"] == "2026-12-23" && request["all_messages"] == "1" && request["did"] == nil)
    }

    @Test func reportsWhatVoipMsSays() async throws {
        await #expect(throws: VoipMsError.api("invalid_credentials")) { try await makeAPI(.json(#"{"status":"invalid_credentials"}"#)).0.numbers() }
        await #expect(throws: VoipMsError.badResponse) { try await makeAPI(.json("<html>maintenance</html>")).0.numbers() }
        await #expect(throws: VoipMsError.badResponse) { try await makeAPI(.json(#"{"status":"success"}"#)).0.sendSMS("Hi", to: alex) }
    }

    @Test func sendsTextsAndPictures() async throws {
        let (sms, smsTransport) = makeAPI(.json(#"{"status":"success","sms":23434}"#))
        #expect(try await sms.sendSMS("Hi", to: alex) == 23434)
        let text = await smsTransport.requests[0]
        #expect(text["method"] == "sendSMS" && text["did"] == me && text["dst"] == alex.contact && text["message"] == "Hi")

        let (mms, mmsTransport) = makeAPI(.json(#"{"status":"success","mms":"88"}"#))
        #expect(try await mms.sendMMS("Look", media: [(Data([1, 2, 3]), "image/jpeg")], to: alex) == 88)
        let picture = await mmsTransport.requests[0]
        #expect(picture["method"] == "sendMMS" && picture["media1"] == "data:image/jpeg;base64,AQID" && picture["media2"] == nil)
    }

    @Test func neverSendsTwiceAfterAnInterruptedConnection() async throws {
        let (api, transport) = makeAPI(.failure(.interrupted("timed out")))
        await #expect(throws: VoipMsError.interrupted("timed out")) { try await api.sendSMS("Hi", to: alex) }
        #expect(await transport.requests.count == 1)
    }

    @Test func triesAgainWhenThatIsSafe() async throws {
        let (send, sendTransport) = makeAPI(.failure(.unreachable("offline")), .json(#"{"status":"success","sms":1}"#))
        #expect(try await send.sendSMS("Hi", to: alex) == 1)
        #expect(await sendTransport.requests.count == 2)
        let (read, readTransport) = makeAPI(.failure(.interrupted("reset")))
        await #expect(throws: VoipMsError.self) { try await read.numbers() }
        #expect(await readTransport.requests.count == 3)
    }

    @Test func writesMultipartForms() {
        let body = VoipMsHTTPTransport.multipartBody([("message", "Hé\n& more")], boundary: "X")
        #expect(String(decoding: body, as: UTF8.self) == "--X\r\nContent-Disposition: form-data; name=\"message\"\r\n\r\nHé\n& more\r\n--X--\r\n")
    }
}

@Suite struct SynchronizerTests {
    private func day(_ text: String) -> Date { VoipMsAPI.formatter("yyyy-MM-dd HH:mm").date(from: text)! }

    private func texts(_ from: String, _ to: String) -> [String] {
        let format = VoipMsAPI.formatter("yyyy-MM-dd")
        return Synchronizer.periods(from: day(from), to: day(to)).map { "\(format.string(from: $0.from)) \(format.string(from: $0.to))" }
    }

    @Test func splitsLongPeriods() {
        #expect(texts("2026-12-24 08:00", "2026-12-24 21:00") == ["2026-12-24 2026-12-24"])
        #expect(texts("2026-12-25 00:01", "2026-12-24 23:59") == ["2026-12-24 2026-12-24"])
        // Across the end of daylight saving time.
        #expect(texts("2026-10-20 00:00", "2026-11-20 12:00") == ["2026-10-20 2026-11-20"])
        #expect(texts("2026-01-01 12:00", "2026-08-01 12:00") == ["2026-01-01 2026-04-01", "2026-04-01 2026-06-30", "2026-06-30 2026-08-01"])
    }

    @Test func savesOnlyTheChosenNumbers() async throws {
        let store = try makeStore()
        let (api, _) = makeAPI(.json("""
            {"status":"success","sms":[
              {"id":"1","date":"2026-12-24 09:30:00","type":"1","did":"\(me)","contact":"6145550111","message":"Mine"},
              {"id":"2","date":"2026-12-24 09:30:00","type":"1","did":"6145550199","contact":"6145550111","message":"Other line"}]}
            """))
        let now = day("2026-12-24 12:00")
        let added = try await Synchronizer(api: api, store: store).sync(.recent(since: nil), dids: [me], startDate: now, now: now)
        #expect(added.map(\.text) == ["Mine"])
    }

    @Test func recentStartsAtTheLastSyncOrTheNewestMessage() async throws {
        let store = try makeStore()
        let now = day("2026-12-24 12:00")
        _ = try await store.insert([ServerMessage(voipID: 1, date: day("2026-12-20 10:00"), isIncoming: true, conversationID: alex, text: "Hi")])
        for (since, expected) in [(nil, "2026-12-20"), (day("2026-12-18 10:00"), "2026-12-18"), (day("2026-12-24 00:30"), "2026-12-23")] {
            let (api, transport) = makeAPI(.json(#"{"status":"no_sms"}"#))
            _ = try await Synchronizer(api: api, store: store).sync(.recent(since: since), dids: [me], startDate: .distantPast, now: now)
            #expect(await transport.requests.map { $0["from"] } == [expected])
        }
    }

    @Test func aFailureSavesNothing() async throws {
        let store = try makeStore()
        let message = #"{"status":"success","sms":[{"id":"1","date":"2026-01-05 09:30:00","type":"1","did":"6145550100","contact":"6145550111","message":"Old"}]}"#
        let (api, _) = makeAPI(.json(message), .json(#"{"status":"invalid_credentials"}"#))
        await #expect(throws: VoipMsError.api("invalid_credentials")) {
            try await Synchronizer(api: api, store: store).sync(.full(restoreDeleted: false), dids: [me], startDate: day("2026-01-01 00:00"), now: day("2026-06-01 00:00"))
        }
        #expect(try await store.messages(in: alex, limit: 5).isEmpty)
    }
}
