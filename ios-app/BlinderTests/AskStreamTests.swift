import XCTest
@testable import Blinder

/// The NDJSON stream of POST /api/ask: line splitting and event decoding.
final class AskStreamTests: XCTestCase {
    // MARK: Event decoding

    func testDecodesMeta() throws {
        let json = #"{"type":"meta","question_id":"q1","language":"fr","intent":"read","window":{"from":"a","to":"b"},"#
            + #""confidence":0.71,"said_not_sure":false,"frame_ids":["f1","f2"],"model":"claude-sonnet-5-5","tts":true}"#
        let line = Data(json.utf8)
        let event = try AskEvent.decode(line: line)
        XCTAssertEqual(event, .meta(.init(
            questionId: "q1", language: "fr", intent: "read", confidence: 0.71, saidNotSure: false,
            frameIds: ["f1", "f2"], model: "claude-sonnet-5-5", tts: true
        )))
    }

    func testDecodesTextAudioErrorDone() throws {
        XCTAssertEqual(try AskEvent.decode(line: Data(#"{"type":"text","text":"A door is ahead."}"#.utf8)),
                       .text("A door is ahead."))

        let pcm = Data([0x01, 0x02, 0x03, 0x04])
        let audioLine = Data(#"{"type":"audio","seq":3,"format":"pcm_s16le_22050_mono","data":"\#(pcm.base64EncodedString())"}"#.utf8)
        XCTAssertEqual(try AskEvent.decode(line: audioLine),
                       .audio(.init(seq: 3, format: "pcm_s16le_22050_mono", data: pcm)))

        XCTAssertEqual(try AskEvent.decode(line: Data(#"{"type":"error","code":"llm_unavailable","text":"Sorry."}"#.utf8)),
                       .error(code: "llm_unavailable", text: "Sorry."))

        let done = try AskEvent.decode(line: Data(#"{"type":"done","answer":"A door.","latency_ms":{"total":1900},"safety_hits":1}"#.utf8))
        guard case let .done(payload) = done else { return XCTFail("expected done, got \(done)") }
        XCTAssertEqual(payload.answer, "A door.")
        XCTAssertEqual(payload.safetyHits, 1)
        XCTAssertEqual(payload.latencyMs.values.first, 1900)
    }

    func testDecodesTTSUnavailable() throws {
        let event = try AskEvent.decode(line: Data(#"{"type":"tts_unavailable","from_text_index":1}"#.utf8))
        XCTAssertEqual(event, .ttsUnavailable(fromTextIndex: 1))
        // A missing or negative index means "from the first sentence".
        XCTAssertEqual(try AskEvent.decode(line: Data(#"{"type":"tts_unavailable"}"#.utf8)),
                       .ttsUnavailable(fromTextIndex: 0))
        XCTAssertEqual(try AskEvent.decode(line: Data(#"{"type":"tts_unavailable","from_text_index":-4}"#.utf8)),
                       .ttsUnavailable(fromTextIndex: 0))
    }

    func testUnknownEventsAreIgnoredNotFatal() throws {
        XCTAssertEqual(try AskEvent.decode(line: Data(#"{"type":"debug","anything":1}"#.utf8)), .unknown("debug"))
    }

    func testBadAudioIsAnError() {
        XCTAssertThrowsError(try AskEvent.decode(line: Data(#"{"type":"audio","seq":0,"data":"%%%"}"#.utf8)))
        XCTAssertThrowsError(try AskEvent.decode(line: Data("not json".utf8)))
    }

    // MARK: Line buffer

    func testLinesSplitAcrossChunks() {
        var buffer = NDJSONLineBuffer()
        XCTAssertEqual(buffer.append(Data(#"{"type":"te"#.utf8)), [])
        XCTAssertEqual(buffer.append(Data((#"xt","text":"a"}"# + "\n{\"type\":").utf8)),
                       [Data(#"{"type":"text","text":"a"}"#.utf8)])
        XCTAssertEqual(buffer.append(Data((#""done"}"# + "\n").utf8)), [Data(#"{"type":"done"}"#.utf8)])
        XCTAssertNil(buffer.finish())
    }

    func testBlankLinesAndCRLFAreSkipped() {
        var buffer = NDJSONLineBuffer()
        let lines = buffer.append(Data("\n\r\n{\"a\":1}\r\n  \n".utf8))
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines.first.flatMap { String(data: $0, encoding: .utf8) }, "{\"a\":1}\r")
    }

    func testFinalLineWithoutNewline() {
        var buffer = NDJSONLineBuffer()
        XCTAssertEqual(buffer.append(Data(#"{"type":"done"}"#.utf8)), [])
        XCTAssertEqual(buffer.finish(), Data(#"{"type":"done"}"#.utf8))
    }

    // MARK: End to end through APIClient with a stubbed network

    func testAskStreamsEventsInOrder() async throws {
        let body = [
            #"{"type":"meta","question_id":"q9","language":"en","confidence":0.8,"said_not_sure":false,"frame_ids":[],"tts":false}"#,
            #"{"type":"text","text":"A red door is ahead."}"#,
            #"{"type":"tts_unavailable","from_text_index":0}"#,
            #"{"type":"done","answer":"A red door is ahead.","latency_ms":{},"safety_hits":0}"#,
        ].joined(separator: "\n") + "\n"
        StubProtocol.responses = [.success(status: 200, body: Data(body.utf8), chunkSize: 7)]
        let client = APIClient(baseURL: URL(string: "http://blinder.test:8000")!, deviceToken: "blt_test",
                               session: StubProtocol.session())

        var events: [AskEvent] = []
        for try await event in client.ask(AskRequest(question: "What is ahead?", language: "en", sessionId: "s", audio: false)) {
            events.append(event)
        }
        XCTAssertEqual(events.count, 4)
        XCTAssertEqual(events[1], .text("A red door is ahead."))
        XCTAssertEqual(events[2], .ttsUnavailable(fromTextIndex: 0))

        let request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.url?.path, "/api/ask")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer blt_test")
    }

    func testAskRetriesWhenTheConnectionFailsBeforeStreaming() async throws {
        StubProtocol.responses = [
            .failure(URLError(.networkConnectionLost)),
            .success(status: 200, body: Data((#"{"type":"text","text":"Hello."}"# + "\n").utf8), chunkSize: 100),
        ]
        let client = APIClient(baseURL: URL(string: "http://blinder.test:8000")!, deviceToken: "t",
                               session: StubProtocol.session())
        var events: [AskEvent] = []
        for try await event in client.ask(AskRequest(question: "Hi", language: "en", sessionId: nil, audio: false)) {
            events.append(event)
        }
        XCTAssertEqual(events, [.text("Hello.")])
        XCTAssertEqual(StubProtocol.requestCount, 2)
    }

    func testHTTPErrorsCarryTheServerDetail() async throws {
        StubProtocol.responses = [.success(status: 401, body: Data(#"{"detail":"device revoked"}"#.utf8), chunkSize: 100)]
        let client = APIClient(baseURL: URL(string: "http://blinder.test:8000")!, deviceToken: "t",
                               session: StubProtocol.session())
        do {
            for try await _ in client.ask(AskRequest(question: "Hi", language: "en", sessionId: nil, audio: false)) {}
            XCTFail("expected an error")
        } catch let error as APIError {
            XCTAssertEqual(error, .http(status: 401, detail: "device revoked"))
        }
    }

    func testUnpairedClientRefusesAuthenticatedCalls() async {
        let client = APIClient(baseURL: URL(string: "http://blinder.test:8000")!, deviceToken: nil)
        do {
            _ = try await client.config()
            XCTFail("expected notPaired")
        } catch {
            XCTAssertEqual(error as? APIError, .notPaired)
        }
    }

    func testServerAddressValidation() {
        XCTAssertNoThrow(try APIClient(serverAddress: " http://192.168.1.20:8000 ", deviceToken: nil))
        XCTAssertThrowsError(try APIClient(serverAddress: "ftp://host", deviceToken: nil))
        XCTAssertThrowsError(try APIClient(serverAddress: "not a url", deviceToken: nil))
    }

    func testMultipartBody() throws {
        var form = MultipartForm()
        form.addField(name: "language", value: "ar")
        form.addFile(name: "audio", filename: "q.wav", mimeType: "audio/wav", data: Data([1, 2, 3]))
        var request = URLRequest(url: URL(string: "http://x")!)
        form.apply(to: &request)
        let body = try XCTUnwrap(request.httpBody)
        let text = try XCTUnwrap(String(bytes: body, encoding: .utf8))
        XCTAssertTrue(text.contains("name=\"language\"\r\n\r\nar\r\n"))
        XCTAssertTrue(text.contains("filename=\"q.wav\"\r\nContent-Type: audio/wav"))
        XCTAssertTrue(text.hasSuffix("--\(form.boundary)--\r\n"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "multipart/form-data; boundary=\(form.boundary)")
    }
}

/// A URLProtocol that answers requests from a scripted list, delivering bodies in small
/// chunks so the line buffer is exercised like on a real network.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    enum Response {
        case success(status: Int, body: Data, chunkSize: Int)
        case failure(URLError)
    }

    // Tests in this class run one at a time (XCTest default), so plain statics are enough.
    nonisolated(unsafe) static var responses: [Response] = []
    nonisolated(unsafe) static var lastRequest: URLRequest?
    nonisolated(unsafe) static var requestCount = 0

    static func session() -> URLSession {
        requestCount = 0
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lastRequest = request
        Self.requestCount += 1
        guard !Self.responses.isEmpty else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        switch Self.responses.removeFirst() {
        case let .failure(error):
            client?.urlProtocol(self, didFailWithError: error)
        case let .success(status, body, chunkSize):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/x-ndjson"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            var offset = 0
            while offset < body.count {
                let end = min(offset + chunkSize, body.count)
                client?.urlProtocol(self, didLoad: body.subdata(in: offset..<end))
                offset = end
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
