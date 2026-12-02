import ImageIO
import CoreGraphics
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
    case "selftest":
        selftest()
        documentSelfTest()
        voiceSelfTest()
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
    case "colordebug":
        // native-eval colordebug <image> x y w h: the clusters of that box.
        let numbers = arguments.dropFirst(3).compactMap(Double.init)
        guard let image = Images.load(media), let whole = PixelImage(cgImage: image) else { exit(1) }
        let (pixels, aimedBox) = ColorEval.aimed(whole, at: CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]))
        let objectBox = aimedBox ?? .zero
        let region = ColorAnalyzer.region(boxes: [("object", objectBox)], frameAspect: Double(image.width) / Double(image.height))
        let reading = ColorAnalyzer.analyze(pixels, region: region, sceneEV: nil)
        print("region", region, "gains", ColorAnalyzer.whiteBalanceGains(pixels) as Any)
        for cluster in reading.clusters {
            print(String(format: "%.2f L %.0f a %.0f b %.0f C %.0f h %.0f", cluster.share, cluster.lab.l, cluster.lab.a, cluster.lab.b, cluster.lab.chroma, cluster.lab.hue), cluster.color.text(.english))
        }
    case "trafficdebug":
        // native-eval trafficdebug <image> x y w h: the reader's votes on that crop.
        let numbers = arguments.dropFirst(3).compactMap(Double.init)
        guard let image = Images.load(media), let pixels = PixelImage(cgImage: image),
              let crop = pixels.cropped(CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])) else { exit(1) }
        let step = max(1, Int((Double(max(crop.width, crop.height)) / 160).rounded(.up)))
        var hsv: [HSV] = []
        for y in stride(from: 0, to: crop.height, by: step) { for x in stride(from: 0, to: crop.width, by: step) { hsv.append(ColorScience.hsv(crop.rgb(x, y))) } }
        let votes = TrafficLightReader.Votes(hsv)
        print("crop \(crop.width)x\(crop.height) samples \(hsv.count) red \(votes.pixels[.red]?.count ?? 0) halo \(votes.redHalo) amber \(votes.pixels[.amber]?.count ?? 0) green \(votes.pixels[.green]?.count ?? 0) cores \(votes.cores.count)")
        var hues = [Int](repeating: 0, count: 36)
        let values = hsv.map(\.v).sorted()
        let lit = max(0.55, min(values[values.count / 2] + 0.25, 0.8))
        for pixel in hsv where pixel.v >= lit && pixel.s >= 0.2 { hues[Int(pixel.h / 10) % 36] += 1 }
        print("lit threshold \(lit); lit hue histogram (10° bins):", hues.enumerated().filter { $0.element > 0 }.map { "\($0.offset * 10):\($0.element)" }.joined(separator: " "))
        print(TrafficLightReader.read(crop))
        print(lampShapeNumbers(crop))
    case "regress":
        // native-eval regress <ios-app/BlinderTests/Resources>: the reader on the unit tests' own photos.
        for name in ["traffic-red-figure", "traffic-green-figures", "traffic-red-overexposed", "traffic-green-small",
                     "traffic-dark-housing", "color-trees", "color-sky"] {
            let url = media.appendingPathComponent(name + ".jpg")
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let pixels = PixelImage(cgImage: image) else { print("cannot load", name); continue }
            print(name, TrafficLightReader.read(pixels))
        }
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
