import CoreGraphics
import Foundation
import Synchronization

/// How wide the camera sees, for distances from box sizes (`Distance`): tan(half the field of
/// view) across the portrait frame's height and across its width, after the stabilization crop.
nonisolated struct CameraOptics: Sendable, Equatable {
    var tanHalfHeight: Double
    var tanHalfWidth: Double

    /// The iPhone 15's main camera at 1080p (about 70° across the sensor's long side), until the
    /// running camera reports its own (Camera/CameraController.swift).
    static let typical = CameraOptics(landscapeHorizontalFOV: 70)

    private static let running = Mutex(typical)

    /// The running camera's optics (`typical` before the camera has started once).
    static var current: CameraOptics {
        get { running.withLock { $0 } }
        set { running.withLock { $0 = newValue } }
    }
}

nonisolated extension CameraOptics {
    /// `degrees` is `AVCaptureDevice.activeFormat.videoFieldOfView`: the horizontal field of view
    /// of the landscape sensor, which is the HEIGHT of our portrait 1080x1920 frames. The width
    /// follows from the 9:16 aspect; standard video stabilization crops about 10 % off both.
    init(landscapeHorizontalFOV degrees: Double, widthOverHeight: Double = 9.0 / 16.0, stabilizationCrop: Double = 0.1) {
        let tanLongSide = tan(degrees * .pi / 360) * (1 - stabilizationCrop)
        self.init(tanHalfHeight: tanLongSide, tanHalfWidth: tanLongSide * widthOverHeight)
    }
}

/// A kind of thing's real size in metres, to tell its distance from its box.
nonisolated struct RealSize: Sendable, Equatable {
    let height: Double
    let width: Double

    static let door = RealSize(height: 2.03, width: 0.85)
    static let car = RealSize(height: 1.5, width: 1.8)
    static let busOrTruck = RealSize(height: 3.0, width: 2.5)
    static let motorcycle = RealSize(height: 1.2, width: 0.8)
    /// Bicycles and scooters.
    static let bicycle = RealSize(height: 1.0, width: 0.6)
    static let person = RealSize(height: 1.7, width: 0.5)

    /// The size for a vocabulary id; nil when there is no reliable one (stairs, poles, obstacles,
    /// furniture: those keep the box rule, `ObjectAlertPolicy.isClose`).
    static func of(_ id: String) -> RealSize? {
        switch id {
        case "door": door
        case "car", "taxi": car
        case "bus", "truck": busOrTruck
        case "motorcycle": motorcycle
        case "bicycle", "scooter", "motor_scooter": bicycle
        case "person": person
        default: nil
        }
    }
}

/// How far away something is, from its box and its real size: a pinhole camera. The iPhone 15
/// has no LiDAR, so this is an estimate (boxes are loose and the phone tilts: about ±30 %).
nonisolated enum Distance {
    /// A box edge this close to the frame's edge is cut off by it.
    static let edgeMargin = 0.02
    /// A thing cut off on both axes fills the view: it counts as this near (under 1 m).
    static let fillsTheView = 0.8

    /// Metres to the thing in `box` (normalized, top-left origin, on the portrait frame):
    /// realHeight / (2·tan(vFOV/2)·boxHeight). When the box's top or bottom is cut off by the
    /// frame, its width counts instead, against the real width; cut off both ways, under 1 m.
    /// `margin`: how near the frame's edge a box edge counts as cut off (doors use a wider one).
    static func metres(to box: CGRect, size: RealSize, optics: CameraOptics, margin: Double = edgeMargin) -> Double {
        let (top, bottom) = (Double(box.minY), Double(box.maxY))
        let (left, right) = (Double(box.minX), Double(box.maxX))
        let cutTopOrBottom = top <= margin || bottom >= 1 - margin
        let cutLeftOrRight = left <= margin || right >= 1 - margin
        if !cutTopOrBottom, box.height > 0 {
            return size.height / (2 * optics.tanHalfHeight * Double(box.height))
        }
        if !cutLeftOrRight, box.width > 0 {
            return size.width / (2 * optics.tanHalfWidth * Double(box.width))
        }
        return fillsTheView
    }
}
