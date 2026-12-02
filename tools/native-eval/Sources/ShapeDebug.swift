import CoreGraphics
import Foundation

/// Diagnostics only: the lamp patch's bounding-box aspect and fill, as `TrafficLightReader.shape` measures them
/// (the patch is found the same way as in `read`).
func lampShapeNumbers(_ crop: PixelImage) -> String {
    let step = max(1, Int((Double(max(crop.width, crop.height)) / 160).rounded(.up)))
    let columns = (crop.width + step - 1) / step
    var hsv: [HSV] = []
    for y in stride(from: 0, to: crop.height, by: step) { for x in stride(from: 0, to: crop.width, by: step) { hsv.append(ColorScience.hsv(crop.rgb(x, y))) } }
    let votes = TrafficLightReader.Votes(hsv)
    guard let color = votes.color(sampleCount: hsv.count) else { return "no colour" }
    var coloured = votes.pixels[color] ?? []
    if color == .red { coloured += votes.pixels[.amber] ?? [] }
    let lamp = TrafficLightReader.largestPatch(coloured, columns: columns)
    guard !lamp.isEmpty else { return "empty" }
    func range(_ values: [Int]) -> ClosedRange<Int> {
        let sorted = values.sorted()
        let low = sorted[Int(Double(sorted.count - 1) * 0.02)], high = sorted[Int(Double(sorted.count - 1) * 0.98)]
        return low...max(low, high)
    }
    let xs = range(lamp.map { $0 % columns }), ys = range(lamp.map { $0 / columns })
    let inside = lamp.filter { xs.contains($0 % columns) && ys.contains($0 / columns) }.count
    let fill = Double(inside) / Double(xs.count * ys.count)
    return String(format: "%@ lamp %d px, %dx%d cells, aspect %.2f, fill %.2f → %@", color.rawValue, lamp.count, xs.count, ys.count,
                  Double(ys.count) / Double(xs.count), fill, TrafficLightReader.shape(of: lamp, columns: columns).rawValue)
}
