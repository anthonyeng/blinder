import os

/// One logger per area. Use `privacy: .public` only for values that are not personal.
nonisolated enum Log {
    private static let subsystem = "edu.blinder.app"
    static let app = Logger(subsystem: subsystem, category: "app")
    static let camera = Logger(subsystem: subsystem, category: "camera")
    static let pipeline = Logger(subsystem: subsystem, category: "pipeline")
    static let stream = Logger(subsystem: subsystem, category: "stream")
    static let speech = Logger(subsystem: subsystem, category: "speech")
    static let network = Logger(subsystem: subsystem, category: "network")
    static let warnings = Logger(subsystem: subsystem, category: "warnings")
}
