import Foundation

/// Errors from talking to the Blinder server.
nonisolated enum APIError: Error, Equatable, LocalizedError {
    case signedOut
    case invalidServerURL
    case http(status: Int, detail: String)
    case badResponse

    var errorDescription: String? {
        let language = AppLanguage.current
        return switch self {
        case .signedOut: L10n.string("This phone is not signed in to Blinder.", language)
        case .invalidServerURL: L10n.string("The server address is not valid.", language)
        case let .http(status, detail): L10n.string("Server error \(status): \(detail)", language)
        case .badResponse: L10n.string("The server sent an unexpected response.", language)
        }
    }

    /// The server refused this phone's token: 401 (signed out, password reset, account
    /// deleted) or 403 (account disabled, or a family member's website account).
    var isAuthFailure: Bool {
        if case let .http(status, _) = self {
            return status == 401 || status == 403
        }
        return false
    }

    /// 402: the token is fine, but the plan for this account has ended (canceled, and the
    /// time already paid for, or the trial, is over). The family member restarts it on the
    /// website; the phone stays signed in.
    var isPlanEnded: Bool {
        if case .http(402, _) = self {
            return true
        }
        return false
    }

    /// A 403 that means "this is a family account: sign in on the website".
    var isFamilyAccount: Bool {
        if case let .http(403, detail) = self {
            return detail.lowercased().contains("family")
        }
        return false
    }
}

/// Every call the app makes to the Blinder server (docs/API.md).
///
/// A value type: when the server address or the sign-in changes, the app makes a new client.
/// It carries no third-party API keys — only this phone's own token for its account.
nonisolated struct APIClient: Sendable {
    /// Told when the server refuses this phone's token on any call (see `APIError.isAuthFailure`),
    /// so the app can go back to its sign-in screen, or says the plan has ended (`isPlanEnded`).
    /// Never called for the sign-in calls themselves: a wrong password is a 401 too.
    typealias AuthFailureHandler = @Sendable (APIError) -> Void

    let baseURL: URL
    let token: String?
    private let session: URLSession
    private let onAuthFailure: AuthFailureHandler?

    init(baseURL: URL, token: String?, session: URLSession = .shared, onAuthFailure: AuthFailureHandler? = nil) {
        self.baseURL = baseURL
        self.token = token
        self.session = session
        self.onAuthFailure = onAuthFailure
    }

    /// Builds a client from the address built into the app or typed in Settings → Advanced.
    init(serverAddress: String, token: String?, session: URLSession = .shared,
         onAuthFailure: AuthFailureHandler? = nil) throws {
        let trimmed = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme, ["http", "https"].contains(scheme),
              url.host != nil
        else { throw APIError.invalidServerURL }
        self.init(baseURL: url, token: token, session: session, onAuthFailure: onAuthFailure)
    }

    // MARK: - Account

    func signUp(_ body: SignUpRequest) async throws -> SignInResponse {
        var request = try request("POST", "/api/account/signup", authenticated: false)
        request.httpBody = try JSONEncoder.api.encode(body)
        return try await send(request)
    }

    func signIn(_ body: SignInRequest) async throws -> SignInResponse {
        var request = try request("POST", "/api/account/signin", authenticated: false)
        request.httpBody = try JSONEncoder.api.encode(body)
        return try await send(request)
    }

    func signInWithApple(_ body: AppleSignInRequest) async throws -> SignInResponse {
        var request = try request("POST", "/api/account/apple", authenticated: false)
        request.httpBody = try JSONEncoder.api.encode(body)
        return try await send(request)
    }

    func account() async throws -> Account {
        try await send(request("GET", "/api/account"))
    }

    /// This phone's token stops working on the server.
    func signOut() async throws {
        try await sendNoContent(request("POST", "/api/account/signout"))
    }

    /// Deletes the account and everything that came from it (frames, questions, every phone).
    func deleteAccount() async throws {
        try await sendNoContent(request("DELETE", "/api/account"))
    }

    // MARK: - JSON endpoints

    func config() async throws -> ServerConfig {
        try await send(request("GET", "/api/config"))
    }

    /// The items the phone's MobileCLIP should look for now (asked every 10 s while streaming).
    func vocabulary() async throws -> VocabularyFocus {
        try await send(request("GET", "/api/vocabulary"))
    }

    func liveKitToken() async throws -> LiveKitTokenResponse {
        try await send(request("POST", "/api/livekit/token"))
    }

    func sendAlert(_ alert: AlertRequest) async throws -> AlertResponse {
        var request = try request("POST", "/api/alerts")
        request.httpBody = try JSONEncoder.api.encode(alert)
        return try await send(request)
    }

    /// The person may be in danger: tell the family (Safety/DangerMonitor). 201 for a new alert,
    /// 200 with the same alert when one of the same kind was sent in the last 60 s.
    func sendDangerAlert(_ alert: DangerAlertRequest) async throws -> DangerAlertResponse {
        var request = try request("POST", "/api/danger-alerts")
        request.httpBody = try JSONEncoder.api.encode(alert)
        request.timeoutInterval = 15 // the snapshot makes it a bigger request than most
        return try await send(request)
    }

    /// "I'm OK": the family sees the alert as cancelled.
    func cancelDangerAlert(id: String) async throws -> DangerAlertCancelResponse {
        let escaped = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return try await send(request("POST", "/api/danger-alerts/\(escaped)/cancel"))
    }

    func sendClientTiming(questionID: String, timing: ClientTiming) async throws {
        var request = try request("POST", "/api/questions/\(questionID)/client-timing")
        request.httpBody = try JSONEncoder.api.encode(timing)
        try await sendNoContent(request)
    }

    // MARK: - Multipart uploads

    /// Lite mode: one blurred JPEG frame (faces were blurred before this point).
    func uploadFrame(jpeg: Data, capturedAt: Date, sessionID: String, scores: FrameScores?) async throws
        -> FrameUploadResponse {
        var form = MultipartForm()
        form.addFile(name: "image", filename: "frame.jpg", mimeType: "image/jpeg", data: jpeg)
        form.addField(name: "captured_at", value: APITime.string(from: capturedAt))
        form.addField(name: "session_id", value: sessionID)
        if let scores {
            form.addField(name: "sharpness", value: String(scores.sharpness))
            form.addField(name: "brightness", value: String(scores.brightness))
            form.addField(name: "novelty", value: String(scores.novelty))
        }
        var request = try request("POST", "/api/frames")
        form.apply(to: &request)
        return try await send(request)
    }

    /// Speech-to-text fallback when on-device recognition is unavailable for the language.
    func transcribe(audio: Data, filename: String, mimeType: String, language: AppLanguage) async throws -> STTResponse {
        var form = MultipartForm()
        form.addFile(name: "audio", filename: filename, mimeType: mimeType, data: audio)
        form.addField(name: "language", value: language.rawValue)
        var request = try request("POST", "/api/stt")
        request.timeoutInterval = 20
        form.apply(to: &request)
        return try await send(request)
    }

    // MARK: - Fixed phrases in the server's voice

    /// A fixed phrase ("ready": "Blinder is ready.") in the ElevenLabs voice the answers are spoken
    /// in, as a WAV file; nil when the server has no voice (204: no ElevenLabs key).
    func phraseAudio(_ key: String, language: String) async throws -> Data? {
        var path = URLComponents()
        path.path = "/api/tts/phrase"
        path.queryItems = [URLQueryItem(name: "key", value: key), URLQueryItem(name: "language", value: language)]
        var request = try request("GET", path.string ?? "/api/tts/phrase")
        request.setValue("audio/wav", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 4 // a cached clip on the local server; after this the phone's voice says it
        let (data, response) = try await session.data(for: request)
        try verify(response, data, for: request)
        guard (response as? HTTPURLResponse)?.statusCode != 204, !data.isEmpty else { return nil }
        return data
    }

    // MARK: - Asking (streamed NDJSON)

    /// Sends a question and streams the answer events as they arrive.
    ///
    /// Connection failures are retried (twice, with backoff) only while nothing has been
    /// received yet; once the answer started streaming, a failure ends the stream.
    func ask(_ body: AskRequest) -> AsyncThrowingStream<AskEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = try request("POST", "/api/ask")
                    request.httpBody = try JSONEncoder.api.encode(body)
                    request.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
                    request.timeoutInterval = 30
                    try await streamWithRetry(request, into: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func streamWithRetry(
        _ request: URLRequest,
        into continuation: AsyncThrowingStream<AskEvent, any Error>.Continuation
    ) async throws {
        var attempt = 0
        while true {
            var received = false
            do {
                try await stream(request) { event in
                    received = true
                    continuation.yield(event)
                }
                return
            } catch let error as URLError where !received && attempt < 2 {
                attempt += 1
                Log.network.notice("ask failed before streaming (\(error.code.rawValue, privacy: .public)), retry \(attempt)")
                try await Task.sleep(for: .milliseconds(300 * attempt))
            }
        }
    }

    /// Reads the response in chunks and turns complete lines into events.
    private func stream(_ request: URLRequest, onEvent: (AskEvent) -> Void) async throws {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            var body = Data()
            for try await byte in bytes.prefix(4096) { body.append(byte) }
            try verify(response, body, for: request)
            return
        }

        var lines = NDJSONLineBuffer()
        var chunk = Data()
        chunk.reserveCapacity(16 * 1024)
        for try await byte in bytes {
            chunk.append(byte)
            // A newline ends at least one line; hand the chunk to the line buffer then.
            if byte == UInt8(ascii: "\n") {
                for line in lines.append(chunk) {
                    try onEvent(AskEvent.decode(line: line))
                }
                chunk.removeAll(keepingCapacity: true)
            }
        }
        for line in lines.append(chunk) {
            try onEvent(AskEvent.decode(line: line))
        }
        if let last = lines.finish() {
            try onEvent(AskEvent.decode(line: last))
        }
    }

    // MARK: - Plumbing
    // feat/native-family: `request`, `send` and `sendNoContent` are internal (were private) so
    // Family/FamilyAPI.swift can add the /api/device/* calls in an extension.

    func request(_ method: String, _ path: String, authenticated: Bool = true) throws -> URLRequest {
        guard let url = URL(string: path, relativeTo: baseURL)?.absoluteURL else { throw APIError.invalidServerURL }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if authenticated {
            guard let token else { throw APIError.signedOut }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func send<Response: Decodable>(_ request: URLRequest) async throws -> Response {
        let (data, response) = try await session.data(for: request)
        try verify(response, data, for: request)
        return try JSONDecoder.api.decode(Response.self, from: data)
    }

    /// For the routes that answer 204 No Content.
    func sendNoContent(_ request: URLRequest) async throws {
        let (data, response) = try await session.data(for: request)
        try verify(response, data, for: request)
    }

    /// `check`, plus: a refused token or an ended plan on an authenticated call is reported
    /// to `onAuthFailure`.
    private func verify(_ response: URLResponse, _ body: Data, for request: URLRequest) throws {
        do {
            try Self.check(response, body)
        } catch let error as APIError {
            if error.isAuthFailure || error.isPlanEnded, request.value(forHTTPHeaderField: "Authorization") != nil {
                onAuthFailure?(error)
            }
            throw error
        }
    }

    /// Turns a non-2xx response into `APIError.http` with FastAPI's `detail` message.
    static func check(_ response: URLResponse, _ body: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw APIError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            struct Detail: Decodable { let detail: String? }
            let detail = (try? JSONDecoder().decode(Detail.self, from: body))?.detail
                ?? String(data: body, encoding: .utf8) ?? ""
            throw APIError.http(status: http.statusCode, detail: detail)
        }
    }
}

// MARK: - Describing a photo (feat/native-narration, Photos/PhotoDescriber.swift)

nonisolated extension APIClient {
    /// POST /api/describe: a photo someone sent (multipart: the JPEG, the language, audio on or
    /// off, where it came from). The answer streams back in /api/ask's NDJSON format, so it is
    /// parsed and played like any answer. Retried like `ask` while nothing has arrived.
    func describePhoto(jpeg: Data, language: AppLanguage, audio: Bool, source: String)
        -> AsyncThrowingStream<AskEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = try request("POST", "/api/describe")
                    var form = MultipartForm()
                    form.addFile(name: "image", filename: "photo.jpg", mimeType: "image/jpeg", data: jpeg)
                    form.addField(name: "language", value: language.rawValue)
                    form.addField(name: "audio", value: audio ? "true" : "false")
                    form.addField(name: "source", value: source)
                    form.apply(to: &request)
                    request.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
                    request.timeoutInterval = 45 // the upload, then Claude looking at a full photo
                    try await streamWithRetry(request, into: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// A minimal multipart/form-data body builder.
nonisolated struct MultipartForm: Sendable {
    let boundary = "blinder-\(UUID().uuidString)"
    private(set) var body = Data()

    mutating func addField(name: String, value: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }

    mutating func addFile(name: String, filename: String, mimeType: String, data: Data) {
        let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n"
        body.append(Data((header + "Content-Type: \(mimeType)\r\n\r\n").utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }

    func apply(to request: inout URLRequest) {
        var finished = body
        finished.append(Data("--\(boundary)--\r\n".utf8))
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = finished
    }
}

// MARK: - Every line in the server's voice (Speech/ServerVoice.swift)

nonisolated extension APIClient: ServerSpeechSource {
    /// POST /api/tts/say: one line in the server's ElevenLabs voice (WAV), or why not. A refusal
    /// never signs the phone out (no `onAuthFailure`): the phone's voice simply says the line.
    func sayAudio(_ text: String, language: String) async throws -> SayAudio {
        struct Body: Encodable {
            let text: String
            let language: String
        }
        var request = try request("POST", "/api/tts/say")
        request.httpBody = try JSONEncoder.api.encode(Body(text: text, language: language))
        request.setValue("audio/wav", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 10
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.badResponse }
        if http.statusCode == 200, !data.isEmpty {
            return .audio(data, voice: http.value(forHTTPHeaderField: "X-Blinder-Voice"))
        }
        struct Refusal: Decodable { let code: String? }
        let fallback = switch http.statusCode {
        case 404: "not_found"
        case 429: "rate_limited"
        default: "http_\(http.statusCode)"
        }
        let code = (try? JSONDecoder().decode(Refusal.self, from: data))?.code ?? fallback
        let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
        return .refused(code: code, retryAfter: retryAfter)
    }
}
