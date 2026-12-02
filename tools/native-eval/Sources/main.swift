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
    case "dump":
        // native-eval dump <image> <language>: the raw document reading and the units the app would say.
        let url = media
        let language = AppLanguage(rawValue: arguments.count > 3 ? arguments[3] : "en") ?? .english
        guard let image = Images.load(url), let buffer = Images.pixelBuffer(image) else { print("cannot load"); exit(1) }
        let reading = try await DocumentRecognizer.read(buffer, language: language)
        print("title:", reading.content.title ?? "-")
        for placed in reading.content.blocks { print("block:", placed.block, placed.box) }
        print("data:", reading.content.data)
        print("barcodes:", reading.barcodes)
        for unit in DocumentScript.units(reading.content, language: language) { print("unit:", unit) }
    case "colors":
        let rows = ColorEval.run(media: media)
        emit(ColorEval.report(rows), rows)
    case "light":
        let rows = LightEval.run(media: media)
        emit(LightEval.report(rows), rows)
    case "traffic":
        let rows = TrafficEval.run(media: media)
        emit(TrafficEval.report(rows), rows)
    case "barcodes":
        let rows = await BarcodeEval.run(media: media, lookups: Int(option("--lookups") ?? "0") ?? 0)
        emit(BarcodeEval.report(rows), rows)
    case "pointing":
        let rows = await PointingEval.run(media: media)
        emit(PointingEval.report(rows), rows)
    default:
        print("unknown feature \(feature)")
        exit(2)
    }
} catch {
    print("error: \(error)")
    exit(1)
}
