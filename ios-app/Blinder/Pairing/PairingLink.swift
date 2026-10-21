import Foundation

/// The content of the pairing QR code shown on the dashboard:
/// `blinder://pair?server=http%3A%2F%2F172.16.186.59%3A8000&code=482913`
nonisolated struct PairingLink: Sendable, Equatable {
    let serverURL: String
    let code: String

    init?(url: URL) {
        guard url.scheme?.lowercased() == "blinder", url.host?.lowercased() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }
        let server = items.first { $0.name == "server" }?.value ?? ""
        let code = items.first { $0.name == "code" }?.value ?? ""
        self.init(server: server, code: code)
    }

    init?(string: String) {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(url: url)
    }

    /// Also used by the manual-entry form.
    init?(server: String, code: String) {
        let server = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = code.filter { !$0.isWhitespace }
        guard code.count == 6, code.allSatisfy(\.isASCIIDigit),
              let url = URL(string: server), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil
        else { return nil }
        // Normalize: no trailing slash, so paths join cleanly.
        serverURL = server.hasSuffix("/") ? String(server.dropLast()) : server
        self.code = code
    }
}

nonisolated private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
