import Foundation

// native-eval <feature> <media dir> [--out results.md] [--json results.json] [--hot]
let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    print("usage: native-eval classes|sound|documents|barcodes|colors|light|traffic|pointing <media dir> [--out file.md] [--json file.json] [--hot]")
    exit(2)
}
let feature = arguments[1]
let media = URL(fileURLWithPath: arguments[2])
func option(_ name: String) -> String? {
    arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
}
func emit(_ markdown: String, _ json: some Encodable) {
    print(markdown)
    if let out = option("--out") { try? markdown.write(toFile: out, atomically: true, encoding: .utf8) }
    if let path = option("--json") {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? encoder.encode(json).write(to: URL(fileURLWithPath: path))
    }
}
do {
    switch feature {
    case "classes":
        print(SoundEval.knownClasses().joined(separator: "\n"))
    case "sweep":
        let table = try SoundEval.sweep(media: media)
        emit(table, [String]())
    case "trace":
        let kind = SoundKind(rawValue: arguments[3])!
        for file in arguments.dropFirst(4) { print(file, try SoundEval.trace(media.appendingPathComponent(file), kind: kind)) }
    case "sound":
        let results = try SoundEval.run(media: media, overlapping: !arguments.contains("--hot"))
        emit(SoundEval.report(results), results)
    case "documents":
        let language = option("--app-language").flatMap(AppLanguage.init(rawValue:))
        let rows = await DocumentEval.run(media: media, appLanguage: language)
        emit(DocumentEval.report(rows), rows)
    default:
        print("unknown feature \(feature)")
        exit(2)
    }
} catch {
    print("error: \(error)")
    exit(1)
}
