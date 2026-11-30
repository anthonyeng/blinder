import CoreImage
import Foundation
import MLX
import MLXLMCommon
import MLXNN
import MLXVLM
import Tokenizers

/// Apple's FastVLM (CVPR 2025) on the phone's GPU with MLX Swift: one image + one prompt in,
/// a short description out. Used by `OfflineDescriber` when the server can't be reached.
///
/// The model is mlx-swift-lm's own FastVLM implementation (MLXVLM), loaded from a folder of
/// MLX weights (`OfflineModel`). The tokenizer is swift-transformers' (`Tokenizers`).
/// This file has no app dependencies, so the Mac benchmark compiles the very same code.
actor FastVLMEngine {
    struct Result: Sendable {
        let text: String
        /// From handing over the image to the first generated token (image encoding + prefill).
        let firstToken: Duration
        let total: Duration
        let tokens: Int
    }

    enum EngineError: Error {
        case emptyAnswer
    }

    private let directory: URL
    /// The language model (Qwen2-0.5B) is quantized to this many bits right after loading,
    /// which saves RAM on the phone; the vision encoder (FastViTHD) stays in bf16.
    /// nil: no quantization.
    private let languageModelBits: Int?
    private var container: ModelContainer?

    init(directory: URL, languageModelBits: Int? = 8) {
        self.directory = directory
        self.languageModelBits = languageModelBits
    }

    var isLoaded: Bool { container != nil }

    /// Reads the weights (about 1 s on an A16 for the 0.5B model). Called once, then kept.
    func load() async throws {
        guard container == nil else { return }
        // Small buffer cache: the phone also runs the camera pipeline and Core ML models.
        Memory.cacheLimit = 32 * 1024 * 1024
        let container = try await VLMModelFactory.shared.loadContainer(
            from: directory, using: TransformersTokenizerLoader())
        if let bits = languageModelBits {
            await container.perform { context in
                quantize(model: context.model, groupSize: 64, bits: bits) { path, _ in
                    path.hasPrefix("language_model")
                }
                eval(context.model)
            }
            Memory.clearCache()
        }
        self.container = container
    }

    /// Runs the model once on a small blank image: the first run compiles the GPU kernels
    /// (about 6 s on an M5), so the first real question doesn't pay for it.
    func warmUp() async {
        let blank = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        _ = try? await describe(blank, prompt: "Describe.", maxTokens: 2)
    }

    /// Frees the model (about 1.3 GB), e.g. on a memory warning.
    func unload() {
        container = nil
        Memory.clearCache()
    }

    /// Describes `image`. Greedy decoding (temperature 0): the same frame gives the same answer.
    func describe(_ image: CIImage, prompt: String, maxTokens: Int = 80) async throws -> Result {
        try await load()
        guard let container else { throw EngineError.emptyAnswer }
        let started = ContinuousClock.now
        var input = UserInput(prompt: prompt, images: [.ciImage(image)])
        input.processing.resize = nil
        let prepared = try await container.prepare(input: input)
        let parameters = GenerateParameters(maxTokens: maxTokens, temperature: 0)
        var text = ""
        var firstToken: Duration?
        var tokens = 0
        for await event in try await container.generate(input: prepared, parameters: parameters) {
            if Task.isCancelled { break }
            switch event {
            case let .chunk(chunk):
                if firstToken == nil { firstToken = ContinuousClock.now - started }
                text += chunk
            case let .info(info):
                tokens = info.generationTokenCount
            default:
                break
            }
        }
        try Task.checkCancellation()
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw EngineError.emptyAnswer }
        let total = ContinuousClock.now - started
        return Result(text: answer, firstToken: firstToken ?? total, total: total, tokens: tokens)
    }
}

/// mlx-swift-lm 3 takes its tokenizer through a protocol; this adapts swift-transformers'
/// `AutoTokenizer` to it (the same code the `#huggingFaceTokenizerLoader()` macro expands to).
struct TransformersTokenizerLoader: MLXLMCommon.TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        TokenizerBridge(try await AutoTokenizer.from(modelFolder: directory))
    }
}

private struct TokenizerBridge: MLXLMCommon.Tokenizer {
    let upstream: any Tokenizers.Tokenizer

    init(_ upstream: any Tokenizers.Tokenizer) {
        self.upstream = upstream
    }

    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
    }

    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }

    func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }

    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    func applyChatTemplate(
        messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
        additionalContext: [String: any Sendable]?
    ) throws -> [Int] {
        do {
            return try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext)
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}
