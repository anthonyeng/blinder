import CoreGraphics
import Foundation

/// Where the thing is, from its box: the bearing for the 3D sound, how near it is for the beat.
///
/// - **Azimuth** (left/right, degrees, + = right): the box centre against the camera's horizontal
///   field of view, `atan((x − 0.5) · 2 · tan(hFOV/2))` — a pinhole camera.
/// - **Elevation** (up/down, degrees, + = up): the same with the vertical position and field of view.
/// - **Distance**: `Distance.metres` (the watch alerts' pinhole estimate) when the thing has a known
///   real size (`FinderGeometry.realSize`), else the box's size.
nonisolated enum FinderGeometry {
    /// Within this many degrees of straight ahead counts as centred (a haptic tick, a higher tone).
    static let centredDegrees = 8.0
    /// "Close": within 1 m when the distance is known, else a box this big (square root of its area).
    static let closeMetres = 1.0
    static let closeBoxSide = 0.3

    static func azimuth(of box: CGRect, optics: CameraOptics) -> Double {
        degrees(atan((Double(box.midX) - 0.5) * 2 * optics.tanHalfWidth))
    }

    static func elevation(of box: CGRect, optics: CameraOptics) -> Double {
        degrees(atan((0.5 - Double(box.midY)) * 2 * optics.tanHalfHeight))
    }

    static func isCentred(azimuth: Double) -> Bool {
        abs(azimuth) <= centredDegrees
    }

    /// Real sizes for things people look for (height × width, metres), besides the ones the watch
    /// alerts already know (`RealSize.of`: doors, vehicles, people).
    static func realSize(_ id: String) -> RealSize? {
        if let known = RealSize.of(id) { return known }
        return switch id {
        case "cup": RealSize(height: 0.10, width: 0.08)
        case "bottle", "water_bottle": RealSize(height: 0.25, width: 0.08)
        case "cell_phone": RealSize(height: 0.15, width: 0.075)
        case "remote": RealSize(height: 0.18, width: 0.05)
        case "laptop": RealSize(height: 0.22, width: 0.33)
        case "chair": RealSize(height: 0.9, width: 0.5)
        case "backpack": RealSize(height: 0.45, width: 0.32)
        case "book": RealSize(height: 0.23, width: 0.16)
        case "bowl": RealSize(height: 0.08, width: 0.16)
        case "toilet": RealSize(height: 0.75, width: 0.4)
        case "tv": RealSize(height: 0.6, width: 1.0)
        default: nil
        }
    }

    /// Metres to the thing, when its real size is known.
    static func metres(to box: CGRect, id: String, optics: CameraOptics) -> Double? {
        realSize(id).map { Distance.metres(to: box, size: $0, optics: optics) }
    }

    /// 0 = far (or tiny in the picture) … 1 = right there: 3 m → 0, 0.5 m → 1 when the distance is
    /// known; a box side of 5 % → 0, 50 % → 1 otherwise.
    static func nearness(box: CGRect, metres: Double?) -> Double {
        if let metres {
            return ((3.0 - metres) / 2.5).clamped(to: 0...1)
        }
        let side = (Double(box.width) * Double(box.height)).squareRoot()
        return ((side - 0.05) / 0.45).clamped(to: 0...1)
    }

    static func isClose(box: CGRect, metres: Double?) -> Bool {
        if let metres { return metres <= closeMetres }
        return (Double(box.width) * Double(box.height)).squareRoot() >= closeBoxSide
    }

    /// Seconds between beeps: 1.2 s far away, 0.15 s right there.
    static func beepInterval(nearness: Double) -> Double {
        1.2 - 1.05 * nearness.clamped(to: 0...1)
    }

    /// A point on a sphere of `radius` metres around the listener, for AVAudioEnvironmentNode
    /// (right-handed: +x right, +y up, the listener looks down −z).
    static func position(azimuth: Double, elevation: Double, radius: Double = 1) -> Vector3 {
        let az = azimuth * .pi / 180
        let el = elevation * .pi / 180
        return Vector3(x: radius * sin(az) * cos(el), y: radius * sin(el), z: -radius * cos(az) * cos(el))
    }

    private static func degrees(_ radians: Double) -> Double {
        radians * 180 / .pi
    }
}

/// A direction or a point in 3D (metres, or a rotation rate / gravity in a device's axes).
nonisolated struct Vector3: Sendable, Equatable {
    var x: Double
    var y: Double
    var z: Double

    func dot(_ other: Vector3) -> Double {
        x * other.x + y * other.y + z * other.z
    }

    var length: Double { dot(self).squareRoot() }
}

/// One sighting of the thing in a detection packet.
nonisolated struct FinderSighting: Sendable, Equatable {
    var azimuth: Double
    var elevation: Double
    var nearness: Double
    var metres: Double?
    var close: Bool

    var centred: Bool { FinderGeometry.isCentred(azimuth: azimuth) }

    /// The best box for `target` in a packet (the most confident; ids that stand for it count too,
    /// e.g. YOLOE's `mug` for `cup`), or nil when it is not there.
    static func best(in items: [DetectionPacket.Item], matching ids: Set<String>, target: String,
                     optics: CameraOptics, minimumConfidence: Double = 0.3) -> FinderSighting? {
        let candidates = items.filter { item in
            item.box != nil && item.conf >= minimumConfidence && ids.contains(item.id)
        }
        guard let item = candidates.max(by: { $0.conf < $1.conf }), let box = item.box else { return nil }
        let metres = FinderGeometry.metres(to: box, id: target, optics: optics)
        return FinderSighting(azimuth: FinderGeometry.azimuth(of: box, optics: optics),
                              elevation: FinderGeometry.elevation(of: box, optics: optics),
                              nearness: FinderGeometry.nearness(box: box, metres: metres), metres: metres,
                              close: FinderGeometry.isClose(box: box, metres: metres))
    }
}
