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
