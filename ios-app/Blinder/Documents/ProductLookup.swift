import Foundation

/// A package's barcode → its name, from Open Food Facts (world.openfoodfacts.org, open data, no key).
///
/// Privacy: only the barcode's digits leave the phone (in the URL), with a generic User-Agent
/// ("Blinder/1.0 (course project)") — no account, no device id, no language, no picture.
nonisolated struct ProductLookup: Sendable {
    struct Product: Sendable, Equatable {
        let name: String
        let brand: String?
    }

    static let userAgent = "Blinder/1.0 (course project)"
    static let timeout: TimeInterval = 4

    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// The product, or nil when Open Food Facts doesn't know it or can't be reached.
    func product(for code: String, language: AppLanguage) async -> Product? {
        guard let url = Self.url(for: code) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            // An unknown code is a 404 with {"status": 0} in API v2.
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 || http.statusCode == 404 else { return nil }
            return Self.parse(data, language: language)
        } catch {
            Log.network.error("Product lookup failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// `https://world.openfoodfacts.org/api/v2/product/<code>.json`, asking only for the names.
    static func url(for code: String) -> URL? {
        guard retailCode(code) == code else { return nil }
        var components = URLComponents(string: "https://world.openfoodfacts.org/api/v2/product/\(code).json")
        components?.queryItems = [URLQueryItem(name: "fields", value: "product_name,product_name_en,product_name_fr,product_name_ar,brands")]
        return components?.url
    }

    /// The name in the person's language when the database has it, else the main one; the first brand.
    static func parse(_ data: Data, language: AppLanguage) -> Product? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["status"] as? Int) == 1, let product = json["product"] as? [String: Any]
        else { return nil }
        func field(_ key: String) -> String? {
            let value = (product[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        let brand = field("brands")?.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) }
        guard let name = field("product_name_\(language.rawValue)") ?? field("product_name") ?? field("product_name_en")
        else {
            return brand.map { Product(name: "", brand: $0) }
        }
        return Product(name: name, brand: brand?.isEmpty == false ? brand : nil)
    }

    /// What Blinder says: "<product>, <brand>." (the brand once, not when the name already has it).
    static func sentence(_ product: Product?, language: AppLanguage) -> String {
        guard let product else { return L10n.string("A barcode; I couldn't find the product.", language) }
        guard !product.name.isEmpty else {
            let brand = product.brand ?? ""
            return L10n.string("A product from \(brand), I couldn't find its name.", language)
        }
        guard let brand = product.brand, !product.name.localizedCaseInsensitiveContains(brand) else {
            return DocumentScript.sentence(product.name)
        }
        return DocumentScript.sentence("\(product.name), \(brand)")
    }

    /// The digits of a retail barcode (EAN-13, UPC-A, EAN-8, GTIN-14) with a right check digit, or of a
    /// UPC-E (8 digits starting with 0 or 1: Vision has checked it); nil otherwise.
    static func retailCode(_ payload: String) -> String? {
        let digits = payload.trimmingCharacters(in: .whitespaces)
        guard digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber), [8, 12, 13, 14].contains(digits.count)
        else { return nil }
        if hasValidCheckDigit(digits) { return digits }
        if digits.count == 8, digits.first == "0" || digits.first == "1" { return digits } // UPC-E
        return nil
    }

    /// GS1 check digit: from the right (check digit excluded), weights 3, 1, 3, 1…
    static func hasValidCheckDigit(_ digits: String) -> Bool {
        let values = digits.compactMap(\.wholeNumberValue)
        guard values.count == digits.count, let check = values.last else { return false }
        let body = values.dropLast().reversed()
        let sum = body.enumerated().reduce(0) { total, item in total + item.element * (item.offset.isMultiple(of: 2) ? 3 : 1) }
        return (10 - sum % 10) % 10 == check
    }
}
