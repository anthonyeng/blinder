import Foundation

// The synthetic lamps of the new unit tests (LightAndTrafficTests), checked here before the simulator runs.
func housing(_ lamp: RGB8, top: Bool) -> PixelImage {
    var bytes: [UInt8] = []
    for y in 0..<150 { for x in 0..<60 {
        let centreY = top ? 25.0 : 75.0
        let c = hypot(Double(x) - 30, Double(y) - centreY) <= 18 ? lamp : RGB8(28, 28, 30)
        bytes += [c.r, c.g, c.b, 255]
    } }
    return PixelImage(width: 60, height: 150, bytes: bytes)
}
func selftest() {
    print("amber 255,90,20:", TrafficLightReader.read(housing(RGB8(255, 90, 20), top: false)))
    print("dim red lens:", TrafficLightReader.read(housing(RGB8(120, 15, 20), top: true)))
    print("red 255,40,30:", TrafficLightReader.read(housing(RGB8(255, 40, 30), top: true)))
    print("amber 255,170,0:", TrafficLightReader.read(housing(RGB8(255, 170, 0), top: false)))
}

/// The new document unit test (OnPhoneVisionTests.testATitleThatStartsAParagraphIsSaidOnce), checked here.
func documentSelfTest() {
    let content = DocumentContent.assemble(
        title: ("TOUTE LA MODE POUR", CGRect(x: 0.2, y: 0.06, width: 0.5, height: 0.03)),
        paragraphs: [("TOUTE LA MODE POUR\nFEMMES HOMMES ET ENFANTS", CGRect(x: 0.17, y: 0.06, width: 0.62, height: 0.06)),
                     ("TOUTE LA MODE POUR", CGRect(x: 0.2, y: 0.9, width: 0.5, height: 0.03))],
        lists: [], tables: [], data: [], lineBoxes: []
    )
    print("title once:", DocumentScript.units(content, language: .french))
}

/// The new voice-language test cases (OnPhoneVisionTests.testPageLanguageChoosesTheVoice), checked here.
func voiceSelfTest() {
    print("voice fr page:", DocumentScript.spokenLanguage(for: "Bienvenue dans notre petit café, ouvert tous les jours.", fallback: .english))
    print("voice ar page:", DocumentScript.spokenLanguage(for: "مرحبا بكم في مقهانا الصغير المفتوح كل يوم", fallback: .english))
    print("voice OK:", DocumentScript.spokenLanguage(for: "OK", fallback: .french))
    print("voice bilingual sign:", DocumentScript.spokenLanguage(for: "Information استعلامات. Informaffon الاتعالمات.", fallback: .english))
    print("voice english + few arabic:", DocumentScript.spokenLanguage(for: "Welcome to the Airport Hotel, all lounges and gates 3-8. فندق", fallback: .french))
}
