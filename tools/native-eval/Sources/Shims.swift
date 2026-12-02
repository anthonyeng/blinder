import CoreVideo
import Foundation

// Thin stand-ins for app types whose files also hold iPhone-only code (they are not what is measured).

/// Same shape as NativeVision/FrameBurst.swift's `SharpFrame` (that file also extends the iOS FramePipeline).
nonisolated struct SharpFrame: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let sharpness: Double
    let brightness: Double
}

/// Same as Ask/AskEvent.swift's `JSONDecoder.api` (that file needs the whole Ask module).
nonisolated extension JSONDecoder {
    static var api: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}
