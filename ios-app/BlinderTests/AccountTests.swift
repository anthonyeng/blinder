import Synchronization
import XCTest
@testable import Blinder

/// Signing in: the Apple nonce, the email form, the device name, and the account API calls.
final class AccountTests: XCTestCase {
    // MARK: Sign in with Apple

    func testNonceIsRandomAndURLSafe() {
        let first = AppleSignIn.randomNonce()
        let second = AppleSignIn.randomNonce()
        XCTAssertEqual(first.count, 32)
        XCTAssertNotEqual(first, second)
        let allowed = CharacterSet(charactersIn: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-._")
        XCTAssertTrue(first.unicodeScalars.allSatisfy(allowed.contains), first)
        XCTAssertEqual(AppleSignIn.randomNonce(length: 64).count, 64)
    }

    func testNonceHashIsLowercaseHexSHA256() {
        // FIPS 180-2 test vector: what the server recomputes from the raw nonce.
        XCTAssertEqual(AppleSignIn.sha256("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(AppleSignIn.sha256(AppleSignIn.randomNonce()).count, 64)
    }

    func testAppleNameIsOptional() {
        var parts = PersonNameComponents()
        parts.givenName = "Maya"
        parts.familyName = "Haddad"
        XCTAssertEqual(AppleSignIn.displayName(parts), "Maya Haddad")
        XCTAssertNil(AppleSignIn.displayName(PersonNameComponents()))
        XCTAssertNil(AppleSignIn.displayName(nil))
    }

    // MARK: Email form

    func testEmailValidationAndNormalization() {
        XCTAssertTrue(AccountForm.isValidEmail("maya@example.com"))
        XCTAssertTrue(AccountForm.isValidEmail("  Maya.Haddad+blinder@Example.co.uk "))
        for bad in ["", "maya", "maya@", "@example.com", "maya@example", "maya@.com", "maya@example.", "ma ya@example.com", "a@b@c.com"] {
            XCTAssertFalse(AccountForm.isValidEmail(bad), bad)
        }
        XCTAssertEqual(AccountForm.normalizedEmail("  Maya@Example.COM \n"), "maya@example.com")
    }

    func testFormProblemsComeOneAtATime() {
        let email = "maya@example.com"
        XCTAssertEqual(AccountForm.problem(email: "nope", password: "", name: "", mode: .signIn), .invalidEmail)
        XCTAssertEqual(AccountForm.problem(email: email, password: "", name: "", mode: .signIn), .passwordMissing)
        XCTAssertNil(AccountForm.problem(email: email, password: "short", name: "", mode: .signIn),
                     "signing in does not judge an existing password's length")
        XCTAssertEqual(AccountForm.problem(email: email, password: "1234567", name: "", mode: .createAccount), .passwordTooShort)
        XCTAssertEqual(AccountForm.problem(email: email, password: "12345678", name: String(repeating: "a", count: 121),
                                           mode: .createAccount), .nameTooLong)
        XCTAssertNil(AccountForm.problem(email: email, password: "12345678", name: "", mode: .createAccount))
    }

    func testWhatThePersonIsTold() {
        let english = AppLanguage.english
        func told(_ status: Int, _ detail: String = "", _ attempt: AccountAttempt = .signIn) -> String {
            AccountMessages.text(for: APIError.http(status: status, detail: detail), attempt: attempt, english)
        }
        XCTAssertEqual(told(401, "wrong email or password"), "Wrong email or password.")
        XCTAssertEqual(told(409, "taken", .createAccount), "An account with this email already exists. Sign in instead.")
        XCTAssertEqual(told(403, "account disabled"), "This account is disabled. Ask the Blinder team for help.")
        XCTAssertEqual(told(403, "this is a family account: sign in on the website"), AccountMessages.familyAccount(english))
        XCTAssertEqual(told(403, "this is a family account: sign in on the website", .apple), AccountMessages.familyAccount(english))
        XCTAssertTrue(AccountMessages.familyAccount(english).hasPrefix("This is a family account"))
        XCTAssertTrue(AccountMessages.familyAccount(.french).hasPrefix("Ceci est un compte famille"))
        XCTAssertEqual(told(429), "Too many tries. Wait a minute, then try again.")
        XCTAssertEqual(told(503, "", .apple), "Sign in with Apple is not set up on this server. Use your email instead.")
        XCTAssertEqual(told(401, "", .apple), AccountMessages.appleFailed(english))
        XCTAssertEqual(AccountMessages.text(for: URLError(.cannotConnectToHost), attempt: .signIn, english),
                       "The server could not be reached. Check the server address and the Wi-Fi.")
        XCTAssertEqual(AccountMessages.text(for: APIError.invalidServerURL, attempt: .signIn, english),
                       "The server address is not valid.")
        // The other two languages
        XCTAssertEqual(AccountMessages.text(for: .passwordTooShort, .french), "Le mot de passe doit contenir au moins 8 caractères.")
        XCTAssertEqual(AccountMessages.text(for: .invalidEmail, .arabic), "أدخل عنوان بريد إلكتروني صالحًا.")
    }

    // MARK: Device name

    func testDeviceNameIsTheModelName() {
        XCTAssertEqual(DeviceName.name(forIdentifier: "iPhone15,4"), "iPhone 15")
        XCTAssertEqual(DeviceName.name(forIdentifier: "iPhone14,5"), "iPhone 13")
        XCTAssertEqual(DeviceName.name(forIdentifier: "iPhone99,9"), "iPhone (iPhone99,9)")
        XCTAssertFalse(DeviceName.current.isEmpty)
        XCTAssertLessThanOrEqual(DeviceName.current.count, 120)
    }

    // MARK: Account API calls (stubbed network)

    func testCreateAccountPostsTheFormWithoutAToken() async throws {
        StubProtocol.responses = [.success(status: 201, body: AccountFixtures.signInBody(), chunkSize: 1_000)]
        let response = try await AccountFixtures.client().signUp(
            SignUpRequest(email: "maya@example.com", password: "12345678", name: "Maya", deviceName: "iPhone 15")
        )
        XCTAssertEqual(response.token, "blt_new")
        XCTAssertEqual(response.account, AccountFixtures.account)

        let request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/account/signup")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(try AccountFixtures.json(request),
                       ["email": "maya@example.com", "password": "12345678", "name": "Maya", "device_name": "iPhone 15"])
    }

    func testSignInAndAppleBodies() async throws {
        StubProtocol.responses = [.success(status: 200, body: AccountFixtures.signInBody(), chunkSize: 1_000)]
        _ = try await AccountFixtures.client().signIn(
            SignInRequest(email: "maya@example.com", password: "pw", deviceName: "iPhone 15")
        )
        var request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.url?.path, "/api/account/signin")
        XCTAssertEqual(try AccountFixtures.json(request), ["email": "maya@example.com", "password": "pw", "device_name": "iPhone 15"])

        StubProtocol.responses = [.success(status: 200, body: AccountFixtures.signInBody(created: true), chunkSize: 1_000)]
        let apple = try await AccountFixtures.client().signInWithApple(
            AppleSignInRequest(identityToken: "eyJ.apple", nonce: "raw-nonce", name: nil, deviceName: "iPhone 15")
        )
        XCTAssertEqual(apple.created, true)
        request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.url?.path, "/api/account/apple")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(try AccountFixtures.json(request),
                       ["identity_token": "eyJ.apple", "nonce": "raw-nonce", "device_name": "iPhone 15"],
                       "no name key on later Apple sign-ins")
    }

    func testAccountSignOutAndDeleteSendThePhonesToken() async throws {
        StubProtocol.responses = [
            .success(status: 200, body: Data(AccountFixtures.accountJSON.utf8), chunkSize: 1_000),
            .success(status: 204, body: Data(), chunkSize: 1),
            .success(status: 204, body: Data(), chunkSize: 1),
        ]
        let api = AccountFixtures.client(token: "blt_mine")
        let account = try await api.account()
        XCTAssertEqual(account, AccountFixtures.account)
        XCTAssertEqual(StubProtocol.lastRequest?.httpMethod, "GET")
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, "/api/account")
        XCTAssertEqual(StubProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer blt_mine")

        try await api.signOut()
        XCTAssertEqual(StubProtocol.lastRequest?.httpMethod, "POST")
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, "/api/account/signout")

        try await api.deleteAccount()
        XCTAssertEqual(StubProtocol.lastRequest?.httpMethod, "DELETE")
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, "/api/account")
        XCTAssertEqual(StubProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer blt_mine")
    }

    func testCreateAccountConflictCarriesTheDetail() async {
        let detail = #"{"detail":"an account with this email already exists"}"#
        StubProtocol.responses = [.success(status: 409, body: Data(detail.utf8), chunkSize: 1_000)]
        do {
            _ = try await AccountFixtures.client().signUp(
                SignUpRequest(email: "maya@example.com", password: "12345678", name: nil, deviceName: "iPhone")
            )
            XCTFail("expected 409")
        } catch {
            XCTAssertEqual(error as? APIError, .http(status: 409, detail: "an account with this email already exists"))
        }
    }

    func testARefusedTokenIsReportedButAWrongPasswordIsNot() async throws {
        let reported = ReportedErrors()
        StubProtocol.responses = [.success(status: 401, body: Data(#"{"detail":"wrong email or password"}"#.utf8), chunkSize: 1_000)]
        do {
            _ = try await AccountFixtures.client { reported.add($0) }
                .signIn(SignInRequest(email: "maya@example.com", password: "bad", deviceName: "iPhone"))
            XCTFail("expected 401")
        } catch {
            XCTAssertEqual(error as? APIError, .http(status: 401, detail: "wrong email or password"))
        }
        XCTAssertEqual(reported.all, [], "a wrong password must not sign anyone out")

        StubProtocol.responses = [.success(status: 401, body: Data(#"{"detail":"invalid token"}"#.utf8), chunkSize: 1_000)]
        _ = try? await AccountFixtures.client(token: "blt_old") { reported.add($0) }.config()
        StubProtocol.responses = [.success(status: 403, body: Data(#"{"detail":"account disabled"}"#.utf8), chunkSize: 1_000)]
        _ = try? await AccountFixtures.client(token: "blt_old") { reported.add($0) }.liveKitToken()
        XCTAssertEqual(reported.all, [.http(status: 401, detail: "invalid token"), .http(status: 403, detail: "account disabled")])
    }

    func testAnEndedPlanIsReportedButIsNotAnAuthFailure() async {
        let ended = APIError.http(status: 402, detail: "the plan for this account has ended")
        XCTAssertTrue(ended.isPlanEnded)
        XCTAssertFalse(ended.isAuthFailure, "an ended plan must not sign the phone out")
        XCTAssertFalse(APIError.http(status: 403, detail: "account disabled").isPlanEnded)
        XCTAssertTrue(APIError.http(status: 403, detail: "this is a family account: sign in on the website").isFamilyAccount)
        XCTAssertFalse(APIError.http(status: 403, detail: "account disabled").isFamilyAccount)

        let reported = ReportedErrors()
        StubProtocol.responses = [.success(status: 402, body: Data(#"{"detail":"the plan for this account has ended"}"#.utf8), chunkSize: 1_000)]
        _ = try? await AccountFixtures.client(token: "blt_ok") { reported.add($0) }.vocabulary()
        XCTAssertEqual(reported.all, [ended])
    }

    func testARefusedTokenWhileAskingIsReported() async {
        let reported = ReportedErrors()
        StubProtocol.responses = [.success(status: 401, body: Data(#"{"detail":"invalid token"}"#.utf8), chunkSize: 100)]
        let api = AccountFixtures.client(token: "t") { reported.add($0) }
        do {
            for try await _ in api.ask(AskRequest(question: "Hi", language: "en", sessionId: nil, audio: false)) {}
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? APIError, .http(status: 401, detail: "invalid token"))
        }
        XCTAssertEqual(reported.all, [.http(status: 401, detail: "invalid token")])
    }
}

/// The app model: signed out → signed in → signed out, deletion, and refused tokens.
@MainActor
final class AccountFlowTests: XCTestCase {
    private let tokenKey = "account-token"

    private func makeModel(keychain: Keychain? = nil) -> (AppModel, Keychain) {
        let suite = "edu.blinder.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let settings = AppSettings(defaults: defaults)
        settings.language = .english
        settings.serverOverride = "http://blinder.test:8000"
        let keychain = keychain ?? Keychain(service: suite)
        let model = AppModel(settings: settings, keychain: keychain, session: StubProtocol.session())
        addTeardownBlock { [tokenKey] in
            keychain.delete(tokenKey)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        return (model, keychain)
    }

    private func signedInModel() async throws -> (AppModel, Keychain) {
        let (model, keychain) = makeModel()
        StubProtocol.responses = [.success(status: 200, body: AccountFixtures.signInBody(), chunkSize: 1_000)]
        try await model.signIn(email: " Maya@Example.com ", password: "12345678")
        return (model, keychain)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("timed out") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testSignInThenSignOut() async throws {
        let (model, keychain) = makeModel()
        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(model.api, "no client without a sign-in")

        StubProtocol.responses = [.success(status: 200, body: AccountFixtures.signInBody(), chunkSize: 1_000)]
        try await model.signIn(email: " Maya@Example.com ", password: "12345678")
        XCTAssertTrue(model.isSignedIn)
        XCTAssertEqual(model.account, AccountFixtures.account)
        XCTAssertEqual(keychain.read(tokenKey), "blt_new")
        let sent = try AccountFixtures.json(XCTUnwrap(StubProtocol.lastRequest))
        XCTAssertEqual(sent["email"], "maya@example.com", "the email goes out trimmed and lowercased")
        XCTAssertEqual(sent["device_name"], DeviceName.current)

        StubProtocol.responses = [.success(status: 204, body: Data(), chunkSize: 1)]
        await model.signOut()
        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(model.account)
        XCTAssertNil(keychain.read(tokenKey))
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, "/api/account/signout")
        XCTAssertEqual(StubProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer blt_new")
    }

    func testSignOutWorksWithoutTheServer() async throws {
        let (model, keychain) = try await signedInModel()
        StubProtocol.responses = [.failure(URLError(.cannotConnectToHost))]
        await model.signOut()
        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(keychain.read(tokenKey))
    }

    func testAFailedSignInKeepsThePhoneSignedOut() async {
        let (model, keychain) = makeModel()
        StubProtocol.responses = [.success(status: 401, body: Data(#"{"detail":"wrong email or password"}"#.utf8), chunkSize: 1_000)]
        do {
            try await model.signIn(email: "maya@example.com", password: "wrong-password")
            XCTFail("expected 401")
        } catch {
            XCTAssertEqual(error as? APIError, .http(status: 401, detail: "wrong email or password"))
        }
        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(keychain.read(tokenKey))
    }

    func testARefusedTokenSignsThePhoneOut() async throws {
        let (model, keychain) = try await signedInModel()
        StubProtocol.responses = [.success(status: 401, body: Data(#"{"detail":"invalid token"}"#.utf8), chunkSize: 1_000)]
        _ = try? await model.api?.config()
        try await waitUntil { !model.isSignedIn }
        XCTAssertNil(keychain.read(tokenKey))
        XCTAssertEqual(model.notice, "You were signed out. Please sign in again.")
    }

    func testADisabledAccountSaysSo() async throws {
        let (model, _) = try await signedInModel()
        StubProtocol.responses = [.success(status: 403, body: Data(#"{"detail":"account disabled"}"#.utf8), chunkSize: 1_000)]
        _ = try? await model.api?.liveKitToken()
        try await waitUntil { !model.isSignedIn }
        XCTAssertEqual(model.notice, "This account is disabled. Ask the Blinder team for help.")
    }

    func testAFamilyAccountTokenSignsThePhoneOutAndSaysWhy() async throws {
        let (model, keychain) = try await signedInModel()
        StubProtocol.responses = [.success(status: 403, body: Data(#"{"detail":"this is a family account: sign in on the website"}"#.utf8), chunkSize: 1_000)]
        _ = try? await model.api?.config()
        try await waitUntil { !model.isSignedIn }
        XCTAssertNil(keychain.read(tokenKey))
        XCTAssertEqual(model.notice, AccountMessages.familyAccount(.english))
    }

    func testAnEndedPlanKeepsThePhoneSignedInWithTheCameraOff() async throws {
        let (model, keychain) = try await signedInModel()
        XCTAssertFalse(model.planEnded)
        let ended = Data(#"{"detail":"the plan for this account has ended"}"#.utf8)
        StubProtocol.responses = [.success(status: 402, body: ended, chunkSize: 1_000)]
        _ = try? await model.api?.liveKitToken()
        try await waitUntil { model.planEnded }
        XCTAssertTrue(model.isSignedIn, "the family member restarts the plan; the person keeps their sign-in")
        XCTAssertEqual(keychain.read(tokenKey), "blt_new")

        // "Try again" while the plan is still ended: still on the plan screen, no camera.
        model.disclaimerAccepted = true
        StubProtocol.responses = [.success(status: 402, body: ended, chunkSize: 1_000)]
        await model.checkPlanAgain()
        XCTAssertTrue(model.planEnded)
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, "/api/config")
        XCTAssertEqual(model.stream.state, .stopped)

        // The server can't be reached: still on the plan screen, saying so, and no camera.
        StubProtocol.responses = [.failure(URLError(.cannotConnectToHost))]
        await model.checkPlanAgain()
        XCTAssertTrue(model.planEnded)
        XCTAssertEqual(model.notice, "Server unreachable. Check that the phone and the server are on the same Wi-Fi.")
        XCTAssertEqual(model.stream.state, .stopped)

        // Signing out from the plan screen goes back to the sign-in screen.
        StubProtocol.responses = [.success(status: 402, body: ended, chunkSize: 1_000)]
        await model.signOut()
        XCTAssertFalse(model.isSignedIn)
        XCTAssertFalse(model.planEnded)
    }

    func testDeleteAccount() async throws {
        let (model, keychain) = try await signedInModel()
        StubProtocol.responses = [.success(status: 204, body: Data(), chunkSize: 1)]
        try await model.deleteAccount()
        XCTAssertEqual(StubProtocol.lastRequest?.httpMethod, "DELETE")
        XCTAssertEqual(StubProtocol.lastRequest?.url?.path, "/api/account")
        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(keychain.read(tokenKey))
        XCTAssertEqual(model.notice, "Your account was deleted.")
    }

    func testAFailedDeletionKeepsThePhoneSignedIn() async throws {
        let (model, keychain) = try await signedInModel()
        StubProtocol.responses = [.failure(URLError(.notConnectedToInternet))]
        do {
            try await model.deleteAccount()
            XCTFail("expected an error")
        } catch {}
        XCTAssertTrue(model.isSignedIn, "nothing was deleted, so the phone stays signed in")
        XCTAssertEqual(keychain.read(tokenKey), "blt_new")
    }

    func testTheOldPairingTokenIsForgotten() {
        let keychain = Keychain(service: "edu.blinder.tests.\(UUID().uuidString)")
        keychain.write("blt_paired", for: "device-token")
        let (model, _) = makeModel(keychain: keychain)
        XCTAssertFalse(model.isSignedIn)
        XCTAssertNil(keychain.read("device-token"))
    }

    func testTheServerAddressComesFromTheBuildUnlessOverridden() throws {
        let suite = "edu.blinder.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        defaults.set("http://192.168.10.55:8000", forKey: "serverURL") // what QR pairing used to store

        let settings = AppSettings(defaults: defaults)
        XCTAssertNil(defaults.string(forKey: "serverURL"), "the address stored by QR pairing is dropped")
        XCTAssertTrue(settings.builtInServerURL.hasPrefix("http"),
                      "BLINDER_SERVER_URL must reach Info.plist intact (the $() trick): \(settings.builtInServerURL)")
        XCTAssertEqual(settings.serverAddress, settings.builtInServerURL)
        settings.serverOverride = " http://10.0.0.5:8000 "
        XCTAssertEqual(settings.serverAddress, "http://10.0.0.5:8000")
        settings.serverOverride = ""
        XCTAssertEqual(settings.serverAddress, settings.builtInServerURL)
    }
}

/// Shared fixtures for the account tests.
enum AccountFixtures {
    static let accountJSON = #"{"id":"u1","email":"maya@example.com","name":"Maya","sign_in":["password"],"#
        + #""plan":"free","created_at":"2026-10-22T08:00:00.000Z"}"#

    static let account = Account(id: "u1", email: "maya@example.com", name: "Maya", signIn: ["password"],
                                 plan: "free", createdAt: "2026-10-22T08:00:00.000Z")

    static func signInBody(created: Bool? = nil) -> Data {
        let extra = created.map { #","created":\#($0)"# } ?? ""
        return Data(#"{"token":"blt_new","account":\#(accountJSON)\#(extra)}"#.utf8)
    }

    static func client(token: String? = nil, onAuthFailure: APIClient.AuthFailureHandler? = nil) -> APIClient {
        APIClient(baseURL: URL(string: "http://blinder.test:8000")!, token: token, session: StubProtocol.session(),
                  onAuthFailure: onAuthFailure)
    }

    /// URLSession hands URLProtocol the body as a stream, not as `httpBody`.
    static func body(_ request: URLRequest) throws -> Data {
        if let data = request.httpBody {
            return data
        }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }

    static func json(_ request: URLRequest) throws -> [String: String] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: body(request)) as? [String: String])
    }
}

/// Collects what `onAuthFailure` reported (it is called off the main actor).
final class ReportedErrors: Sendable {
    private let errors = Mutex<[APIError]>([])

    func add(_ error: APIError) {
        errors.withLock { $0.append(error) }
    }

    var all: [APIError] {
        errors.withLock { $0 }
    }
}
