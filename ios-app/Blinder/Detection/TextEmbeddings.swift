import Foundation

/// The MobileCLIP-S0 text embeddings of every vocabulary item (plus a few "_bg:" background
/// prompts), precomputed on a Mac by models/apple-detection/embed_vocabulary.py — the phone never
/// tokenizes text.
///
/// File format (little endian): "BLVE", UInt32 version = 1, UInt32 dim, UInt32 count, then count ×
/// (UInt8 id length, UTF-8 id, dim × Float16). Vectors are L2-normalized.
nonisolated struct TextEmbeddings: Sendable {
    enum LoadError: Error {
        case badFile
    }

    let ids: [String]
    let dimension: Int
    /// `ids.count × dimension` values, row-major.
    let vectors: [Float]
    private let index: [String: Int]

    static let backgroundPrefix = "_bg:"

    init(ids: [String], dimension: Int, vectors: [Float]) {
        precondition(vectors.count == ids.count * dimension, "one row per id")
        self.ids = ids
        self.dimension = dimension
        self.vectors = vectors
        index = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    }

    init(data: Data) throws {
        var reader = Reader(data: data)
        guard try reader.bytes(4) == Data("BLVE".utf8), try reader.uint32() == 1 else { throw LoadError.badFile }
        let dimension = Int(try reader.uint32())
        let count = Int(try reader.uint32())
        var ids: [String] = []
        var vectors: [Float] = []
        ids.reserveCapacity(count)
        vectors.reserveCapacity(count * dimension)
        for _ in 0..<count {
            let length = Int(try reader.uint8())
            guard let id = String(bytes: try reader.bytes(length), encoding: .utf8) else { throw LoadError.badFile }
            ids.append(id)
            let row = try reader.bytes(2 * dimension)
            row.withUnsafeBytes { raw in
                for value in 0..<dimension {
                    let bits = UInt16(raw[2 * value]) | UInt16(raw[2 * value + 1]) << 8
                    vectors.append(Float(Float16(bitPattern: bits)))
                }
            }
        }
        self.init(ids: ids, dimension: dimension, vectors: vectors)
    }

    /// The bundled VocabularyEmbeddings.bin; nil when it is missing (item names from MobileCLIP
    /// are then off, YOLO still works).
    static let bundled: TextEmbeddings? = {
        guard let url = Bundle.main.url(forResource: "VocabularyEmbeddings", withExtension: "bin"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return try? TextEmbeddings(data: data)
    }()

    var backgroundIDs: [String] { ids.filter { $0.hasPrefix(Self.backgroundPrefix) } }

    func row(of id: String) -> Int? { index[id] }

    /// Cosine similarity between a normalized image embedding and the text vector in `row`.
    func cosine(_ embedding: [Float], row: Int) -> Float {
        let start = row * dimension
        var sum: Float = 0
        for offset in 0..<dimension {
            sum += embedding[offset] * vectors[start + offset]
        }
        return sum
    }

    private struct Reader {
        let data: Data
        var offset = 0

        mutating func bytes(_ count: Int) throws -> Data {
            guard offset + count <= data.count else { throw LoadError.badFile }
            defer { offset += count }
            return data.subdata(in: data.startIndex + offset..<data.startIndex + offset + count)
        }

        mutating func uint8() throws -> UInt8 {
            try bytes(1)[0]
        }

        mutating func uint32() throws -> UInt32 {
            let raw = try bytes(4)
            return (0..<4).reduce(UInt32(0)) { value, byte in value | UInt32(raw[raw.startIndex + byte]) << (8 * UInt32(byte)) }
        }
    }
}
