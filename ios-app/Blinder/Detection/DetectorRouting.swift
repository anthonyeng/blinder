import Foundation

/// The phone's three box detectors (ItemDetector). A packet does not say which one boxed an item:
/// YOLO11's and Everyday's boxes go out as `src: "yolo"`, YOLOE-Blinder's as `src: "open"`.
nonisolated enum BoxModel: String, Sendable, CaseIterable {
    case yolo11, everyday, yoloe
}

/// Which detector owns each of the Everyday model's 80 classes: `detector_routing.json`, written by
/// models/everyday/routing.py (per class, the model with the best AP50 on the held-out val photos;
/// models/everyday/results/routing.md). For these classes the phone keeps the owner's boxes only
/// (`ItemDetector.routedBoxes`): YOLO11 is better at people and phones, Everyday at doors and stairs,
/// YOLOE at wallets and keys.
nonisolated struct DetectorRouting: Sendable, Equatable {
    static let resourceName = "detector_routing"

    struct InvalidFile: Error, CustomStringConvertible {
        let description: String
    }

    /// Vocabulary id → the model whose boxes are kept for it.
    let owners: [String: BoxModel]
    /// An id YOLO11 or YOLOE sends for one of these classes under another name → that class's id
    /// (YOLOE's `armchair` → `chair`, `mug` → `cup`): routed like the class, as the evaluation scored it.
    let aliases: [String: String]

    init(owners: [String: BoxModel], aliases: [String: String] = [:]) {
        self.owners = owners
        self.aliases = aliases
    }

    /// `{"_about": "...", "person": "yolo11", "door": "everyday", …, "_aliases": {"armchair": "chair"}}`:
    /// keys starting with `_` are not classes.
    init(jsonData: Data) throws {
        guard let object = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw InvalidFile(description: "not a JSON object")
        }
        var owners: [String: BoxModel] = [:]
        for (id, value) in object where !id.hasPrefix("_") {
            guard let name = value as? String, let model = BoxModel(rawValue: name) else {
                throw InvalidFile(description: "\(id): \(value) is not yolo11, everyday or yoloe")
            }
            owners[id] = model
        }
        guard !owners.isEmpty else { throw InvalidFile(description: "no classes") }
        self.init(owners: owners, aliases: object["_aliases"] as? [String: String] ?? [:])
    }

    /// detector_routing.json from `bundle`; nil when it is missing or unreadable (every detector
    /// then keeps the boxes it reports, ItemDetector.routedBoxes).
    static func bundled(in bundle: Bundle = .main) -> DetectorRouting? {
        guard let url = bundle.url(forResource: resourceName, withExtension: "json") else {
            Log.pipeline.notice("detector_routing.json is not bundled: every detector keeps its boxes")
            return nil
        }
        do {
            return try DetectorRouting(jsonData: Data(contentsOf: url))
        } catch {
            Log.pipeline.error("detector_routing.json is unreadable: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// The routed class an id stands for (itself, or what it is an alias of); nil outside the
    /// routed classes.
    func routedID(_ id: String) -> String? {
        if owners[id] != nil { return id }
        if let alias = aliases[id], owners[alias] != nil { return alias }
        return nil
    }

    /// The model that owns the class an id stands for; nil outside the routed classes.
    func owner(of id: String) -> BoxModel? {
        routedID(id).flatMap { owners[$0] }
    }

    /// Every id that stands for a routed class (the classes and their aliases).
    var routedIDs: Set<String> {
        Set(owners.keys).union(aliases.keys.filter { owners[aliases[$0] ?? ""] != nil })
    }
}
